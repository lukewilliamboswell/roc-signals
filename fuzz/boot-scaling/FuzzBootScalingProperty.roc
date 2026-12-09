import star.Bench
import star.Fuzz
import star.Star
import star.Target
import engine.Engine
import engine.EngineHost
import pf.WebBoot

## Booting a page costs work linear in its boot bytes and its first frame:
## the host's boot bytes are read once (`engine/design.md`, "Boot,
## declarations and untargeted input"), the platform's sections are decoded
## once, and the first frame mounts each row once. Three boots are measured
## at n and 4n:
##
## - `rows`: boot bytes carrying an adapter section of n initial rows, which
##   the program's builder decodes into a table cell and an `each` of n
##   rows, the first frame drawing every one (`driver.init`);
## - `declarations`: a program with a declaration section of 16n bytes,
##   encoded for the host (`driver.keys`) and mounted (`driver.init`);
## - `storage`: Web boot bytes holding n saved storage entries, read by the
##   platform (`WebBoot.read`), as a page with saved data boots.
##
## Each must request fewer than five times the bytes at 4n (a linear boot
## requests four times, a quadratic one sixteen) and give the expected
## first frame; the workloads fit retired instructions against `Linear`.
## Every gate measures a page or value it then releases, so the boot's own
## result is not counted against it.
Boot : [Rows, Declarations, Storage]

Input : { boot : Boot, count : U64 }

## The program's adapter section of `n` rows: tag 1, a length, and each
## row's key as eight little-endian bytes.
row_section : U64 -> List(U8)
row_section = |n| {
	body = (0.U64).until(n).fold(List.with_capacity(8 * n), |acc, k| put_u64(acc, k))
	put_u32([1], body.len()).concat(body)
}

put_u32 : List(U8), U64 -> List(U8)
put_u32 = |bytes, v| bytes.concat([v.to_u8_wrap(), (v // 256).to_u8_wrap(), (v // 65536).to_u8_wrap(), (v // 16777216).to_u8_wrap()])

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |bytes, v| put_u32(put_u32(bytes, v % 4294967296), v // 4294967296)

## The rows of the adapter section: every eighth byte after the header
## starts a key (keys stay below 2^32 here).
read_rows : List(U8) -> List(U64)
read_rows = |adapter| {
	count = (adapter.len() - 5) // 8
	(0.U64).until(count).fold(
		List.with_capacity(count),
		|acc, i| {
			at = 5 + 8 * i
			b = |o| (adapter.get(at + o) ?? 0).to_u64()
			acc.append(b(0) + 256 * b(1) + 65536 * b(2) + 16777216 * b(3))
		},
	)
}

BootRoom := [BootRoom]

store = Engine.store(BootRoom.BootRoom, { items: Engine.table(Engine.Table.empty({})), count: Engine.cell(0.U64) }.Engine.Cells)

cells = store.cells()

## A program whose first frame is the rows its boot bytes carry.
rows_program : Engine.Program(_)
rows_program = EngineHost.program_raw_store(
	{},
	|adapter| {
		keys = read_rows(adapter)
		table = Engine.Table.from_list(keys.map(|key| { key, row: key })) ?? crash "boot-scaling: distinct keys refused"
		{
			start: store.with_initial(cells.items, table).with_initial(cells.count, keys.len()),
			view: Engine.element(
				"ul",
				[],
				[
					Engine.text_s(cells.count.signal().map(U64.to_str)),
					Engine.each(Engine.const(Engine.Rows.distinct(keys.map(U64.to_str), |s| s)), |row| Engine.element("li", [], [Engine.text_s(row.key())])),
				],
			),
		}
	},
)

## The host's boot bytes of `n` rows.
rows_boot : U64 -> List(U8)
rows_boot = |n| EngineHost.write_mount_raw(row_section(n), { namespace: Html, prefix: Unprefixed, local: "div" }, Legacy)

## A program with four declaration sections totalling `n` bytes (each within
## `engine/design.md`'s 65,536-byte section bound up to 262,144 total bytes).
declared : U64 -> Engine.Program({})
declared = |n| {
	part = n // 4
	(0.U64).until(4).fold(
		Engine.program(|| Engine.element("p", [], [Engine.text("declared")])),
		|prog, i| EngineHost.with_declaration(prog, { section: (20 + i).to_u8_wrap(), bytes: List.repeat(7, part), entries: [] }),
	)
}

## Web boot bytes with `n` saved storage entries.
storage_boot : U64 -> List(U8)
storage_boot = |n| WebBoot.write_environment({ storage: (0.U64).until(n).fold(List.with_capacity(n), |acc, i| acc.append(("key ${i.to_str()}", "value ${i.to_str()}"))) }, 8388608)

## One boot of `count`, measured: its requested bytes and a check of what
## it built (the first frame's length, the declarations, the entries read).
booted! : Boot, U64 => { bytes : U64, size : U64 }
booted! = |boot, count| match boot {
	Rows => {
		driver = EngineHost.driver(rows_program)
		input = rows_boot(count)
		m = Star.measure!("boot", || (driver.init)(input).1.len())
		{ bytes: m.stats.requested_bytes, size: m.value }
	}
	Declarations => {
		driver = EngineHost.driver(declared(16 * count))
		m = Star.measure!("declare", || (driver.keys)().len() + (driver.init)([]).1.len())
		{ bytes: m.stats.requested_bytes, size: m.value }
	}
	Storage => {
		input = storage_boot(count)
		m = Star.measure!(
			"read",
			|| match WebBoot.read(input, []) {
				Ok({ facts, .. }) => facts.storage.len()
				Err(reason) => crash "boot-scaling storage: the boot bytes were refused: ${reason}"
			},
		)
		{ bytes: m.stats.requested_bytes, size: m.value }
	}
}

name_of : Boot -> Str
name_of = |boot| match boot {
	Rows => "rows"
	Declarations => "declarations"
	Storage => "storage"
}

test! : Input => Fuzz.Outcome
test! = |{ boot, count }| {
	subject = "boot-scaling ${name_of(boot)}"
	small = booted!(boot, count)
	large = booted!(boot, 4 * count)
	if boot == Storage and (small.size != count or large.size != 4 * count) {
		crash "${subject}: read ${small.size.to_str()} and ${large.size.to_str()} entries of ${count.to_str()} and ${(4 * count).to_str()}"
	}
	if large.size <= small.size {
		crash "${subject}: the boot of ${(4 * count).to_str()} built no more than the boot of ${count.to_str()}"
	}
	if large.bytes >= 5 * small.bytes {
		crash "${subject}: bytes grew: a boot of ${(4 * count).to_str()} requested ${large.bytes.to_str()} bytes against ${small.bytes.to_str()} at ${count.to_str()}, beyond Below(5)"
	}
	Fuzz.keep
}

boots : List(Boot)
boots = [Rows, Declarations, Storage]

fuzz_target = Fuzz.target_with!({
	name: "boot-scaling",
	examples: boots.map(|boot| Fuzz.example({ name: name_of(boot), revision: "1", make: || { boot, count: 512 } })),
	generator: {
		boot: Fuzz.map(
			Fuzz.u8,
			|byte| match byte % 3 {
				0 => Rows
				1 => Declarations
				_ => Storage
			},
		),
		count: Fuzz.u64_in(64, 1024),
	}.Fuzz,
	test!,
	show: Str.inspect,
})

## One `bench` workload per boot, its instructions at most linear.
bench_workloads : List(Target)
bench_workloads = [
	Bench.workload({ name: "boot rows", cases: sizes, setup: |n| { driver: EngineHost.driver(rows_program), input: rows_boot(n) }, run: |{ driver, input }| (driver.init)(input).1.len(), max_growth: Linear }),
	Bench.workload({ name: "boot declarations", cases: sizes, setup: |n| EngineHost.driver(declared(16 * n)), run: |driver| (driver.keys)().len() + (driver.init)([]).1.len(), max_growth: Linear }),
	Bench.workload({ name: "boot storage", cases: sizes, setup: storage_boot, run: |input| WebBoot.read(input, []).is_ok(), max_growth: Linear }),
]

sizes : List(U64)
sizes = [1024, 2048, 4096, 8192, 16384]

## The same property and saved inputs used by the standalone app and suite,
## and the workloads `fuzz/suites/EngineBench.roc` runs.
FuzzBootScalingProperty := [].{
	target = fuzz_target
	workloads = bench_workloads
}
