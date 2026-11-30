import star.Fuzz
import engine.EngineHost
import pf.WebBoot

## Boot decoding is total over arbitrary bytes. Every accepted nonempty
## input must be the exact encoding of the value it describes: tags, section
## lengths, flags, UTF-8 and storage availability admit no alternative forms.
## Engine-only mount identity round-trips beside app-visible boot facts.
## Empty bytes are the one stated shorthand for the default environment/root.
## Storage-key membership belongs to the program mount, which has the
## declaration catalogue; it is not a structural property of these bytes.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	var $many = []
	for index in 0.U64..<32 {
		$many = $many.append("q${index.to_str()}")
	}
	queries = [[], ["(prefers-color-scheme: dark)"], ["a", "b"], $many]
	for catalogue in queries {
		match mount(bytes, catalogue) {
			Err(_) => {}
			Ok(mounted) => {
				boot = mounted.boot
				if !bytes.is_empty() and write_mount(boot, { root: mounted.root, startup: mounted.startup, max_save_bytes: mounted.max_save_bytes }) != bytes {
					crash "boot decoder accepted a noncanonical encoding"
				}
				if (!boot.storage_available and !boot.storage.is_empty()) or (!boot.session_available and !boot.session.is_empty()) {
					crash "unavailable storage carried pairs"
				}
				if boot.media.map(|(query, _)| query) != catalogue {
					crash "media flags lost declaration order"
				}
			}
		}
	}
	Fuzz.keep
}

fuzz_target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "empty-defaults", revision: "1", make: || [] }),
		Fuzz.example({ name: "sections-defaults", revision: "2", make: || write_boot({}) }),
		Fuzz.example({ name: "all-facts", revision: "3", make: || write_boot({ url: "/a?b#c", storage: [("a", ""), ("a", "two")], session: [("draft", "λ")], online: False, visible: False, now_ms: -123, seed: 340282366920938463463374607431768211455, languages: ["", "en-AU"], zone: WebBoot.zone_unchecked({ name: "test", from_ms: -500, until_ms: 500, offsets: [{ from_ms: -500, minutes: -60 }, { from_ms: 0, minutes: 90 }] }) }) }),
		Fuzz.example({ name: "storage-unavailable", revision: "2", make: || write_boot({ storage_available: False }) }),
		Fuzz.example({ name: "invalid-unavailable-pairs", revision: "2", make: || write_boot({ storage_available: False, storage: [("a", "b")] }) }),
		Fuzz.example({ name: "session-unavailable", revision: "2", make: || write_boot({ session_available: False }) }),
		Fuzz.example({ name: "invalid-unavailable-session-pairs", revision: "2", make: || write_boot({ session_available: False, session: [("draft", "lost")] }) }),
		Fuzz.example({ name: "media-first-paint", revision: "2", make: || write_boot({ media: [("(prefers-color-scheme: dark)", True)] }) }),
		Fuzz.example({ name: "media-order", revision: "2", make: || write_boot({ media: [("a", False), ("b", True)] }) }),
		Fuzz.example({ name: "invalid-media-flag", revision: "2", make: || write_boot({ media: [("a", False), ("b", True)] }).take_first(37).append(2).concat(write_boot({ media: [("a", False), ("b", True)] }).drop_first(38)) }),
		Fuzz.example({ name: "svg-root", revision: "1", make: || write_boot_root({ namespace: Svg, prefix: Unprefixed, local: "svg" }) }),
		Fuzz.example({ name: "svg-uri-alias-root", revision: "1", make: || write_boot_root({ namespace: Uri("http://www.w3.org/2000/svg"), prefix: Unprefixed, local: "foreignObject" }) }),
		Fuzz.example({ name: "custom-xmlns-root", revision: "1", make: || write_boot_root({ namespace: Uri("urn:entry"), prefix: Unprefixed, local: "xmlns" }) }),
		Fuzz.example({ name: "colon-local-root", revision: "1", make: || write_boot_root({ namespace: Svg, prefix: Unprefixed, local: "h:div" }) }),
		Fuzz.example({ name: "prefixed-extension-root", revision: "1", make: || write_boot_root({ namespace: Uri("urn:entry"), prefix: Prefix("e"), local: "entry" }) }),
		Fuzz.example({ name: "invalid-xmlns-prefix-root", revision: "1", make: || write_boot_root({ namespace: Uri("urn:entry"), prefix: Prefix("xmlns"), local: "entry" }) }),
		Fuzz.example({ name: "truncated", revision: "2", make: || write_boot({}).drop_last(1) }),
		Fuzz.example({ name: "extra-tag", revision: "2", make: || write_boot({}).concat([5, 0, 0, 0, 0]) }),
	],
	name: "boot",
	generator: Fuzz.raw_bytes,
	test,
	show: |bytes| Str.inspect(bytes),
})

## The same property, model and saved inputs used by the standalone app and suite.
FuzzBootProperty := [].{
	target = fuzz_target
}

mount : List(U8), List(Str) -> Try({ boot : WebBoot.Boot, root : EngineHost.MountRoot, startup : EngineHost.StartupBoot, max_save_bytes : U64 }, Str)
mount = |bytes, queries| {
	mounted = EngineHost.read_boot_raw(bytes)?
	if !bytes.is_empty() and mounted.adapter.is_empty() {
		return Err("Web boot needs its adapter sections")
	}
	{ facts, files } = WebBoot.read(mounted.adapter, queries)?
	Ok({ boot: facts, root: mounted.root, startup: mounted.startup, max_save_bytes: files.max_save_bytes })
}

write_boot : WebBoot.Boot -> List(U8)
write_boot = |boot| write_mount(boot, { root: { namespace: Html, prefix: Unprefixed, local: "div" }, startup: Legacy, max_save_bytes: 8388608 })

write_boot_root : EngineHost.MountRoot -> List(U8)
write_boot_root = |root| write_mount({}, { root, startup: Legacy, max_save_bytes: 8388608 })

write_mount : WebBoot.Boot, { root : EngineHost.MountRoot, startup : EngineHost.StartupBoot, max_save_bytes : U64 } -> List(U8)
write_mount = |boot, { root, startup, max_save_bytes }| {
	web = WebBoot.write_environment(boot, max_save_bytes)
	prefix = web.len() - 10
	EngineHost.write_mount_raw(web.take_first(prefix), root, startup).concat(web.drop_first(prefix))
}
