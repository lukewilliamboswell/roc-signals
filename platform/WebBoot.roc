import FileCapabilities

## Browser facts and declaration limits for Web programs. Neither an entry
## route nor the reactive store is needed to encode or decode these values.
WebBoot := [].{

	## An offset table over an inclusive UTC-millisecond span, as boot
	## carries it: the first offset starts at `from_ms`; later offsets start
	## strictly later, and every one lies within the span (`check_zone`).
	ZoneTable : { name : Str, from_ms : I64, until_ms : I64, offsets : List({ from_ms : I64, minutes : I32 }) }

	## The user's UTC offsets over an inclusive millisecond span. Opaque:
	## only boot, which checks the table it reads (`check_zone`), and `utc`
	## make one, so reading it never meets a malformed table and needs no
	## check per call.
	Zone :: ZoneTable.{

		## The zone's IANA name as the browser reported it, or `""` when it
		## did not know one.
		name : Zone -> Str
		name = |Zone.(zone)| zone.name

		## Minutes east of UTC at `at_ms`, or `OutsideZone` beyond the span
		## the table covers, where the platform does not guess an offset. A
		## binary search over at most 128 offsets.
		offset_at : Zone, I64 -> Try(I32, [OutsideZone])
		offset_at = |Zone.(zone), at_ms| {
			if at_ms < zone.from_ms or at_ms > zone.until_ms {
				return Err(OutsideZone)
			}
			var $low = 0.U64
			var $high = zone.offsets.len()
			while $low + 1 < $high {
				middle = $low + ($high - $low) // 2
				offset = zone.offsets.get(middle) ?? crash "internal: Zone.offset_at: the middle of a nonempty range has an offset"
				if offset.from_ms <= at_ms {
					$low = middle
				} else {
					$high = middle
				}
			}
			Ok((zone.offsets.get($low) ?? crash "internal: Zone.offset_at: a checked zone has a first offset").minutes)
		}

		## Two zones are equal when they have the same name and the same
		## offsets over the same span: equal zones answer every
		## `offset_at` alike.
		is_eq : _
	}

	## For boot and its harnesses: the zone a checked table describes, or
	## why the table is not one. The only way to make a zone from data.
	zone_from : ZoneTable -> Try(Zone, Str)
	zone_from = |held| check_zone(held).map_ok(|_| Zone.(held))

	## For writers of boot bytes and their harnesses: the table a zone holds.
	zone_table : Zone -> ZoneTable
	zone_table = |Zone.(held)| held

	## For tests of boot's refusals only: a zone from a table that is not
	## checked, so a malformed one can be written and read back.
	zone_unchecked : ZoneTable -> Zone
	zone_unchecked = |held| Zone.(held)

	## UTC has no transitions and is valid for every I64 wall-clock timestamp.
	utc : Zone
	utc = Zone.({ name: "UTC", from_ms: -9223372036854775808, until_ms: 9223372036854775807, offsets: [{ from_ms: -9223372036854775808, minutes: 0 }] })

	## Facts decoded for a boot-based first render or an environment result:
	## the URL, the declared storage
	## keys' values (missing keys are absent), whether the browser is online and
	## the page visible, and whether local storage is available at all. When it is
	## not, the storage list is empty and `StorageSet`/`StorageRemove` do not
	## persist, so an app that relies on reloads surviving can say so. All
	## fields have defaults: a URL of `/`, empty available storage, online
	## and visible, with no media queries, wall time and seed zero, en-US and
	## full-range UTC. Each returned record is an immutable sample; another
	## environment request samples again, and timers supply time through Fired. Pure tests may name only the facts
	## they need; a program supplies declared queries in their declaration order.
	## `primary_modifier` is the system's shortcut modifier, the one
	## `Chord.primary` requires: `Meta` (Command) on macOS and iOS, `Ctrl`
	## elsewhere and by default. It is fixed for the instance; show it in
	## shortcut hints ("⌘B" or "Ctrl+B") rather than building a second
	## keymap from it.
	Boot := {
		url : Str ?? "/",
		storage : List((Str, Str)) ?? [],
		online : Bool ?? True,
		visible : Bool ?? True,
		storage_available : Bool ?? True,
		session : List((Str, Str)) ?? [],
		session_available : Bool ?? True,
		media : List((Str, Bool)) ?? [],
		now_ms : I64 ?? 0,
		seed : U128 ?? 0,
		languages : List(Str) ?? ["en-US"],
		zone : Zone ?? utc,
		save_in_place : Bool ?? False,
		primary_modifier : [Ctrl, Meta] ?? Ctrl,
	}.{

		## Compare all boot facts, including the initial storage and browser
		## environment, when a test needs to assert an exact starting context.
		is_eq : _
	}

	## Values read at boot are declared here; request catalogues are added
	## with `with_ports` or `with_workers`. Defaults let a caller name only
	## what differs, and let later boot declarations leave existing apps intact.
	## zone_days declares the zone probe span on each side of mount (default
	## 366, at most 7305); zero requests only the offset at mount.
	ProgramProps := { storage_keys : List(Str) ?? [], max_inflight : U64 ?? 32, media : List(Str) ?? [], zone_days : U16 ?? 366, session_keys : List(Str) ?? [] }

	## Decode only app-visible sections after the engine-only framing has been
	## separated. This preserves Boot's public shape and section diagnostics.
	read_environment : List(U8), List(Str) -> Try(Boot, Str)
	read_environment = |bytes, queries| WebBoot.read(bytes, queries).map_ok(|value| value.facts)

	## Decode Web-only sections and keep deployment limits beside app facts.
	read : List(U8), List(Str) -> Try({ facts : Boot, files : FileCapabilities.Config }, Str)
	read = |bytes, queries| {
		initial : Boot
		initial = { media: queries.map(|query| (query, False)) }
		var $boot = initial
		if bytes.is_empty() {
			return Ok({ facts: $boot, files: FileCapabilities.defaults })
		}
		var $at = 0.U64
		for section in boot_sections(queries) {
			context = "contract: boot section ${section.tag.to_str()} (${section.name})"
			if $at == bytes.len() {
				return Err("${context} missing section")
			}
			tag = bytes.get($at) ? |_| "${context} missing tag"
			if tag != section.tag {
				return Err("${context} expected tag ${section.tag.to_str()}, got ${tag.to_str()} (unknown, repeated or out-of-order section)")
			}
			length = boot_u32(bytes, $at + 1) ? |reason| "${context} ${reason}"
			start = $at + 5
			if length.to_u64() > bytes.len() - start {
				return Err("${context} truncated body")
			}
			$boot = (section.read)($boot, bytes.sublist({ start, len: length.to_u64() })) ? |reason| "${context} ${reason}"
			$at = start + length.to_u64()
		}
		context = "contract: boot section 15 (file-capabilities)"
		if bytes.get($at) != Ok(FileCapabilities.section) {
			return Err("${context} missing, unknown, repeated or out of order")
		}
		length = (boot_u32(bytes, $at + 1) ? |reason| "${context} ${reason}").to_u64()
		start = $at + 5
		if length > bytes.len() - start {
			return Err("${context} truncated body")
		}
		files = FileCapabilities.decode(bytes.sublist({ start, len: length })) ? |reason| "${context} ${reason}"
		after_files = start + length
		modifier_context = "contract: boot section ${primary_modifier_section.to_str()} (primary-modifier)"
		if bytes.get(after_files) != Ok(primary_modifier_section) {
			return Err("${modifier_context} missing, unknown, repeated or out of order")
		}
		modifier_length = (boot_u32(bytes, after_files + 1) ? |reason| "${modifier_context} ${reason}").to_u64()
		if modifier_length != 1 or bytes.len() != after_files + 6 {
			return Err("${modifier_context} expected a one-byte body at the end of boot")
		}
		primary_modifier = match bytes.get(after_files + 5) {
			Ok(1) => Ctrl
			Ok(2) => Meta
			_ => return Err("${modifier_context} expected 1 (Ctrl) or 2 (Meta)")
		}
		Ok({ facts: { ..$boot, save_in_place: files.save_in_place, primary_modifier }, files })
	}

	## Encode only the declared app-visible facts, without mount or startup data.
	write_environment : Boot, U64 -> List(U8)
	write_environment = |boot, max_save_bytes| {
		location = put_section([], 1, put_str([], boot.url))
		var $storage = put_u32([if (boot.storage_available) 1 else 0], boot.storage.len().to_u32_wrap())
		for (key, value) in boot.storage {
			$storage = put_str(put_str($storage, key), value)
		}
		local = put_section(location, 2, $storage)
		online = put_section(local, 3, [if (boot.online) 1 else 0])
		visible = put_section(online, 4, [if (boot.visible) 1 else 0])
		media = put_section(visible, 6, boot.media.map(|(_, matches)| if (matches) 1 else 0))
		time = put_section(media, 7, put_u64([], boot.now_ms.to_u64_wrap()))
		seed = put_section(time, 8, put_u128([], boot.seed))
		languages = boot.languages.fold(put_u32([], boot.languages.len().to_u32_wrap()), put_str)
		zone = WebBoot.zone_table(boot.zone)
		var $offsets = put_u32(put_u64(put_u64(put_str([], zone.name), zone.from_ms.to_u64_wrap()), zone.until_ms.to_u64_wrap()), zone.offsets.len().to_u32_wrap())
		for offset in zone.offsets {
			$offsets = put_u32(put_u64($offsets, offset.from_ms.to_u64_wrap()), offset.minutes.to_u32_wrap())
		}
		zone_bytes = put_section(put_section(seed, 9, languages), 10, $offsets)
		body = boot.session.fold(put_u32([if (boot.session_available) 1 else 0], boot.session.len().to_u32_wrap()), |bytes, (key, value)| put_str(put_str(bytes, key), value))
		files = put_section(put_section(zone_bytes, 11, body), FileCapabilities.section, FileCapabilities.encode({ save_in_place: boot.save_in_place, max_save_bytes }))
		code = match boot.primary_modifier {
			Ctrl => 1
			Meta => 2
		}
		put_section(files, primary_modifier_section, [code])
	}

	## The boot value of a declared storage key, or `Missing` if it has none.
	boot_storage : Boot, Str -> Try(Str, [Missing])
	boot_storage = |boot, key| match boot.storage.find_first(|(k, _)| k == key) {
		Ok((_, v)) => Ok(v)
		Err(_) => Err(Missing)
	}

	## The session draft read before mount, or Missing when that key was absent.
	boot_session : Boot, Str -> Try(Str, [Missing])
	boot_session = |boot, key| match boot.session.find_first(|(name, _)| name == key) {
		Ok((_, value)) => Ok(value)
		Err(_) => Err(Missing)
	}

	## Read a declared media query's boot value. An undeclared query is an
	## explicit error, so a pure test can catch a misspelt declaration.
	boot_media : Boot, Str -> Try(Bool, [Undeclared])
	boot_media = |boot, query| match boot.media.find_first(|(name, _)| name == query) {
		Ok((_, matches)) => Ok(matches)
		Err(_) => Err(Undeclared)
	}

	## Validate program text before mounting: at most 32 distinct nonempty
	## media queries, each no longer than 256 UTF-8 bytes.
	media_catalogue : List(Str) -> Try(List(Str), Str)
	media_catalogue = |queries| {
		var $seen = []
		for query in queries {
			if $seen.len() >= 32 {
				return Err("contract: more than 32 declared media queries (query \"${query}\" is over the bound)")
			}
			if query.is_empty() or query.count_utf8_bytes() > 256 {
				return Err("contract: media query \"${query}\" must be 1 to 256 UTF-8 bytes")
			}
			if $seen.contains(query) {
				return Err("contract: media query \"${query}\" is declared twice")
			}
			$seen = $seen.append(query)
		}
		Ok(queries)
	}

	## Check storage membership after parsing, while the declared key sets are
	## available. The boot decoder never invents a key or value.
	check_keys : Boot, { local_keys : List(Str), session_keys : List(Str) } -> Try({}, Str)
	check_keys = |boot, { local_keys, session_keys }| {
		check_boot_keys(boot, local_keys)?
		for (key, _) in boot.session {
			if !session_keys.contains(key) {
				return Err("contract: boot section 11 (session-storage) pair for undeclared key ${Str.inspect(key)}")
			}
		}
		Ok({})
	}
}

## Boot's last section: the system's shortcut modifier, after the file
## capabilities. Its tag follows the declaration-only sections 16 and 17.
primary_modifier_section : U8
primary_modifier_section = 18

put_u32 : List(U8), U32 -> List(U8)
put_u32 = |buf, v| buf.append(v.to_u8_wrap()).append(v.shr_zf_wrap(8).to_u8_wrap()).append(v.shr_zf_wrap(16).to_u8_wrap()).append(v.shr_zf_wrap(24).to_u8_wrap())

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |buf, v| put_u32(put_u32(buf, v.to_u32_wrap()), v.shr_zf_wrap(32).to_u32_wrap())

put_str : List(U8), Str -> List(U8)
put_str = |buf, s| {
	var $b = put_u32(buf, s.count_utf8_bytes().to_u32_wrap())
	for byte in s.iter_utf8() {
		$b = $b.append(byte)
	}
	$b
}

## The boot section decoders consume bounded bodies, so a malformed field
## cannot shift the following section. This table is the extension point for
## browser facts; every nonempty payload must contain each row, in order.
boot_sections : List(Str) -> List({ tag : U8, name : Str, read : Boot, List(U8) -> Try(Boot, Str) })
boot_sections = |queries| [
	{
		tag: 1,
		name: "location",
		read: |boot, body| {
			(url, at) = boot_str(body, 0)?
			boot_end(body, at)?
			Ok({ ..boot, url })
		},
	},
	{
		tag: 2,
		name: "local-storage",
		read: |boot, body| {
			available = boot_flag(body, 0)?
			count = boot_u32(body, 1)?.to_u64()
			var $at = 5.U64
			var $pairs = []
			var $index = 0.U64
			while $index < count {
				(key, next) = boot_str(body, $at)?
				(value, end) = boot_str(body, next)?
				$pairs = $pairs.append((key, value))
				$at = end
				$index = $index + 1
			}
			boot_end(body, $at)?
			if !available and !$pairs.is_empty() {
				return Err("pairs while storage is unavailable")
			}
			Ok({ ..boot, storage: $pairs, storage_available: available })
		},
	},
	{
		tag: 3,
		name: "connectivity",
		read: |boot, body| {
			online = boot_flag(body, 0)?
			boot_end(body, 1)?
			Ok({ ..boot, online })
		},
	},
	{
		tag: 4,
		name: "visibility",
		read: |boot, body| {
			visible = boot_flag(body, 0)?
			boot_end(body, 1)?
			Ok({ ..boot, visible })
		},
	},
	{
		tag: 6,
		name: "media",
		read: |boot, body| {
			if body.len() != queries.len() {
				return Err("media flag count differs from declared query count")
			}
			var $pairs = []
			var $at = 0.U64
			for query in queries {
				matches = boot_flag(body, $at)?
				$pairs = $pairs.append((query, matches))
				$at = $at + 1
			}
			Ok({ ..boot, media: $pairs })
		},
	},
	{
		tag: 7,
		name: "time",
		read: |boot, body| {
			now_ms = boot_u64(body, 0)?.to_i64_wrap()
			boot_end(body, 8)?
			Ok({ ..boot, now_ms })
		},
	},
	{
		tag: 8,
		name: "seed",
		read: |boot, body| {
			low = boot_u64(body, 0)?.to_u128()
			high = boot_u64(body, 8)?.to_u128()
			boot_end(body, 16)?
			Ok({ ..boot, seed: low + high.shl_wrap(64) })
		},
	},
	{
		tag: 9,
		name: "languages",
		read: |boot, body| {
			count = boot_u32(body, 0)?.to_u64()
			if count == 0 or count > 16 {
				return Err("expected 1 to 16 languages")
			}
			var $at = 4.U64
			var $languages = []
			while $languages.len() < count {
				(language, after) = boot_str(body, $at)?
				if language.count_utf8_bytes() > 64 {
					return Err("language exceeds 64 UTF-8 bytes")
				}
				$languages = $languages.append(language)
				$at = after
			}
			boot_end(body, $at)?
			Ok({ ..boot, languages: $languages })
		},
	},
	{
		tag: 10,
		name: "time-zone",
		read: |boot, body| {
			(name, after_name) = boot_str(body, 0)?
			from_ms = boot_u64(body, after_name)?.to_i64_wrap()
			until_ms = boot_u64(body, after_name + 8)?.to_i64_wrap()
			count = boot_u32(body, after_name + 16)?.to_u64()
			if count == 0 or count > 128 {
				return Err("expected 1 to 128 zone offsets")
			}
			var $at = after_name + 20
			var $offsets = []
			while $offsets.len() < count {
				start = boot_u64(body, $at)?.to_i64_wrap()
				minutes = boot_u32(body, $at + 8)?.to_i32_wrap()
				$offsets = $offsets.append({ from_ms: start, minutes })
				$at = $at + 12
			}
			boot_end(body, $at)?
			zone = WebBoot.zone_from({ name, from_ms, until_ms, offsets: $offsets })?
			Ok({ ..boot, zone })
		},
	},
	{
		tag: 11,
		name: "session-storage",
		read: |boot, body| {
			available = boot_flag(body, 0)?
			count = boot_u32(body, 1)?.to_u64()
			var $at = 5.U64
			var $pairs = []
			var $index = 0.U64
			while $index < count {
				(key, next) = boot_str(body, $at)?
				(value, end) = boot_str(body, next)?
				$pairs = $pairs.append((key, value))
				$at = end
				$index = $index + 1
			}
			boot_end(body, $at)?
			if !available and !$pairs.is_empty() {
				return Err("pairs while storage is unavailable")
			}
			Ok({ ..boot, session: $pairs, session_available: available })
		},
	},
]

## The zone shape is checked at the boot boundary, the one door to a
## `Zone`. No malformed table is treated as a UTC guess.
check_zone : WebBoot.ZoneTable -> Try({}, Str)
check_zone = |zone| {
	if zone.name.count_utf8_bytes() > 64 {
		return Err("zone name exceeds 64 UTF-8 bytes")
	}
	if zone.from_ms > zone.until_ms {
		return Err("zone span starts after it ends")
	}
	if zone.offsets.is_empty() or zone.offsets.len() > 128 {
		return Err("expected 1 to 128 zone offsets")
	}
	first = zone.offsets.first() ?? crash "internal: zone has no first offset"
	if first.from_ms != zone.from_ms {
		return Err("first zone offset must start at from_ms")
	}
	var $previous = zone.from_ms
	var $first = True
	for offset in zone.offsets {
		if offset.from_ms < zone.from_ms or offset.from_ms > zone.until_ms {
			return Err("zone offset starts outside the span")
		}
		if !$first and offset.from_ms <= $previous {
			return Err("zone offsets must start in strictly ascending order")
		}
		$first = False
		$previous = offset.from_ms
	}
	Ok({})
}

## Read the bits of signed time fields without losing their I64 endpoints.
boot_u64 : List(U8), U64 -> Try(U64, Str)
boot_u64 = |bytes, at| {
	low = boot_u32(bytes, at)?.to_u64()
	high = boot_u32(bytes, at + 4)?.to_u64()
	Ok(low + high.shl_wrap(32))
}

## Seeds cross as exactly sixteen little-endian bytes rather than a number
## converted through JavaScript's narrower integer representation.
put_u128 : List(U8), U128 -> List(U8)
put_u128 = |bytes, seed| {
	var $bytes = bytes
	var $seed = seed
	var $index = 0.U64
	while $index < 16 {
		$bytes = $bytes.append($seed.to_u8_wrap())
		$seed = $seed.shr_zf_wrap(8)
		$index = $index + 1
	}
	$bytes
}

## Read a little-endian length without trapping, including at an empty tail.
boot_u32 : List(U8), U64 -> Try(U32, Str)
boot_u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
	[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err("truncated length")
}

## Text is validated within the section that owns it, never lossily repaired.
boot_str : List(U8), U64 -> Try((Str, U64), Str)
boot_str = |bytes, at| {
	count = boot_u32(bytes, at)?.to_u64()
	start = at + 4
	if count > bytes.len() - start {
		return Err("truncated text")
	}
	text = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| "text is not UTF-8"
	Ok((text, start + count))
}

## Browser flags have exactly two encodings.
boot_flag : List(U8), U64 -> Try(Bool, Str)
boot_flag = |bytes, at| match bytes.get(at) {
	Ok(0) => Ok(False)
	Ok(1) => Ok(True)
	_ => Err("expected a flag (0 or 1)")
}

## Each section consumes its body exactly, including its final field.
boot_end : List(U8), U64 -> Try({}, Str)
boot_end = |bytes, at| if (at == bytes.len()) Ok({}) else Err("unexpected trailing bytes in body")

## Length-prefix a section shared by boot and declaration encoders.
put_section : List(U8), U8, List(U8) -> List(U8)
put_section = |bytes, tag, body| put_u32(bytes.append(tag), body.len().to_u32_wrap()).concat(body)

## Reject values the runtime could not have supplied for this program. The
## structural parser has no program catalogue, so membership is checked here,
## before either the store or the view sees boot data.
check_boot_keys : Boot, List(Str) -> Try({}, Str)
check_boot_keys = |boot, keys| {
	for (key, _) in boot.storage {
		if !keys.contains(key) {
			return Err("contract: boot section 2 (local-storage) pair for undeclared key \"${key}\"")
		}
	}
	Ok({})
}

## Empty boot bytes and a partial Boot record share the public defaults.
expect {
	boot = read_default([])?
	partial : Boot
	partial = { url: "/a" }
	{ boot, partial } == { boot: Boot.{}, partial: Boot.{ url: "/a", online: True, visible: True, storage_available: True, storage: [] } }
}

## Every accepted nonempty payload is the exact encoding of its boot value.
expect {
	boot : Boot
	boot = { url: "/a?q#b", storage: [("theme", "")], online: False, visible: False }
	encoded = write_default(boot)
	decoded = read_default(encoded)?
	{ boot: decoded, bytes: write_default(decoded) } == { boot, bytes: encoded }
}

## Sections reject unknown, repeated, out-of-order and missing tags at the
## section that could not be read, rather than shifting the following fields.
expect {
	location = put_section([], 1, put_str([], "/"))
	local = put_section([], 2, put_u32([1], 0))
	actual = [WebBoot.read_environment([9], []), WebBoot.read_environment(location.concat(location), []), WebBoot.read_environment(local, []), WebBoot.read_environment(location, [])]
	actual == [
		Err("contract: boot section 1 (location) expected tag 1, got 9 (unknown, repeated or out-of-order section)"),
		Err("contract: boot section 2 (local-storage) expected tag 2, got 1 (unknown, repeated or out-of-order section)"),
		Err("contract: boot section 1 (location) expected tag 1, got 2 (unknown, repeated or out-of-order section)"),
		Err("contract: boot section 2 (local-storage) missing section"),
	]
}

## Lengths, UTF-8 and trailing bytes are checked inside their owning section.
expect {
	actual = [WebBoot.read_environment([1], []), WebBoot.read_environment([1, 9, 0, 0, 0], []), WebBoot.read_environment(put_section([], 1, put_str([], "/").append(0)), []), WebBoot.read_environment(put_section([], 1, [1, 0, 0, 0, 255]), [])]
	actual == [
		Err("contract: boot section 1 (location) truncated length"),
		Err("contract: boot section 1 (location) truncated body"),
		Err("contract: boot section 1 (location) unexpected trailing bytes in body"),
		Err("contract: boot section 1 (location) text is not UTF-8"),
	]
}

## Unavailable storage cannot carry pairs, and a program rejects undeclared
## keys before its start callback or view can observe the boot value.
expect {
	boot : Boot
	boot = { storage: [("secret", "value")] }
	unavailable = write_default({ ..boot, storage_available: False })
	{ unavailable: read_default(unavailable), undeclared: check_boot_keys(boot, []), declared: check_boot_keys(boot, ["secret", "secret"]) } == {
		unavailable: Err("contract: boot section 2 (local-storage) pairs while storage is unavailable"),
		undeclared: Err("contract: boot section 2 (local-storage) pair for undeclared key \"secret\""),
		declared: Ok({}),
	}
}

## Media boot flags retain the declared order, and empty bytes supply each
## declared query's False default before the first render.
expect {
	queries = ["(prefers-color-scheme: dark)", "(prefers-reduced-motion: reduce)"]
	boot : WebBoot.Boot
	boot = { media: [(queries.get(0)?, True), (queries.get(1)?, False)] }
	decoded = WebBoot.read_environment(write_default(boot), queries)?
	defaults = WebBoot.read_environment([], queries)?
	{ values: decoded.media, defaults: defaults.media, undeclared: WebBoot.boot_media(decoded, "absent") } == {
		values: boot.media,
		defaults: [(queries.get(0)?, False), (queries.get(1)?, False)],
		undeclared: Err(Undeclared),
	}
}

## A media body has one strict flag per declared query, with no ignored tail.
expect {
	bytes = write_default({ media: [("a", True)] })
	[WebBoot.read_environment(bytes, []).is_err(), WebBoot.read_environment(bytes, ["a", "b"]).is_err(), WebBoot.read_environment(bytes.take_first(37).append(2).concat(bytes.drop_first(38)), ["a"]).is_err(), WebBoot.read_environment(bytes.append(0), ["a"]).is_err()] == [True, True, True, True]
}

## The media catalogue's bounds follow program text, and reject a duplicate
## rather than silently making two declarations one.
expect {
	var $queries = []
	for index in 0.U64..<32 {
		$queries = $queries.append("q${index.to_str()}")
	}
	queries = $queries
	{ full: WebBoot.media_catalogue(queries).is_ok(), excess: WebBoot.media_catalogue(queries.append("last")).is_err(), empty: WebBoot.media_catalogue([""]).is_err(), long: WebBoot.media_catalogue([Str.repeat("x", 257)]).is_err(), duplicate: WebBoot.media_catalogue(["a", "a"]).is_err() } == {
		full: True,
		excess: True,
		empty: True,
		long: True,
		duplicate: True,
	}
}

## Signed wall time, all seed bits and bounded author data survive the wire.
expect {
	boot : WebBoot.Boot
	boot = { now_ms: -9223372036854775808, seed: 340282366920938463463374607431768211455, languages: ["", "en-AU"], zone: WebBoot.zone_unchecked({ name: "test", from_ms: -100, until_ms: 100, offsets: [{ from_ms: -100, minutes: -60 }, { from_ms: 0, minutes: 90 }] }) }
	read_default(write_default(boot)) == Ok(boot)
}

## Zone lookup includes both endpoints and gives each transition its new
## offset; a table that breaks the zone rules makes no zone.
expect {
	zone = WebBoot.zone_from({ name: "test", from_ms: -100.I64, until_ms: 100.I64, offsets: [{ from_ms: -100.I64, minutes: -60.I32 }, { from_ms: 0.I64, minutes: 90.I32 }] })?
	[-101.I64, -100, -1, 0, 100, 101].map(|at| zone.offset_at(at)) == [Err(OutsideZone), Ok(-60), Ok(-60), Ok(90), Ok(90), Err(OutsideZone)]
		and WebBoot.utc.offset_at(-9223372036854775808) == Ok(0)
		and WebBoot.utc.offset_at(9223372036854775807) == Ok(0)
		and WebBoot.zone_from({ name: "x", from_ms: 0, until_ms: 1, offsets: [{ from_ms: 1, minutes: 0 }] }).is_err()
}

## Boot rejects malformed language and zone facts instead of repairing them.
expect {
	base : WebBoot.Boot
	base = {}
	utc_table = WebBoot.zone_table(WebBoot.utc)
	bad = [
		{ ..base, languages: [] },
		{ ..base, languages: List.repeat("x", 17) },
		{ ..base, languages: [Str.repeat("λ", 33)] },
		{ ..base, zone: WebBoot.zone_unchecked({ ..utc_table, name: Str.repeat("x", 65) }) },
		{ ..base, zone: WebBoot.zone_unchecked({ ..utc_table, from_ms: 1, until_ms: 0 }) },
		{ ..base, zone: WebBoot.zone_unchecked({ ..utc_table, offsets: [] }) },
		{ ..base, zone: WebBoot.zone_unchecked({ ..utc_table, offsets: [{ from_ms: 0, minutes: 0 }] }) },
		{ ..base, zone: WebBoot.zone_unchecked({ name: "x", from_ms: 0, until_ms: 1, offsets: [{ from_ms: 0, minutes: 0 }, { from_ms: 0, minutes: 1 }] }) },
		{ ..base, zone: WebBoot.zone_unchecked({ name: "x", from_ms: 0, until_ms: 1, offsets: [{ from_ms: 0, minutes: 0 }, { from_ms: 2, minutes: 1 }] }) },
	]
	bad.all(|boot| read_default(write_default(boot)).is_err()) and read_default(write_default({ zone: WebBoot.zone_unchecked({ name: "", from_ms: 0, until_ms: 0, offsets: [{ from_ms: 0, minutes: -2147483648 }] }) })).is_ok()
}

## Session values retain their own availability, independent of local storage.
expect {
	boot = read_default(write_default({ storage: [("saved", "old")], session: [("draft", "new λ")] }))?
	{ session: WebBoot.boot_session(boot, "draft"), local: WebBoot.boot_storage(boot, "saved"), missing: WebBoot.boot_session(boot, "absent"), unavailable: read_default(write_default({ session_available: False, session: [("draft", "x")] })).is_err() } == { session: Ok("new λ"), local: Ok("old"), missing: Err(Missing), unavailable: True }
}

read_default : List(U8) -> Try(WebBoot.Boot, Str)
read_default = |bytes| WebBoot.read_environment(bytes, [])

write_default : WebBoot.Boot -> List(U8)
write_default = |boot| WebBoot.write_environment(boot, FileCapabilities.defaults.max_save_bytes)

## The primary modifier is boot's last section: Meta survives the wire, and
## a missing section, a code other than 1 or 2, a longer body and trailing
## bytes are each refused rather than read as Control.
expect {
	meta = write_default({ primary_modifier: Meta })
	ctrl = write_default({})
	without = ctrl.drop_last(6)
	{
		meta: read_default(meta).map_ok(|boot| boot.primary_modifier),
		ctrl: read_default(ctrl).map_ok(|boot| boot.primary_modifier),
		missing: read_default(without).is_err(),
		zero: read_default(without.concat(put_section([], 18, [0]))).is_err(),
		three: read_default(without.concat(put_section([], 18, [3]))).is_err(),
		long: read_default(without.concat(put_section([], 18, [2, 0]))).is_err(),
		trailing: read_default(meta.append(0)).is_err(),
	} == { meta: Ok(Meta), ctrl: Ok(Ctrl), missing: True, zero: True, three: True, long: True, trailing: True }
}
