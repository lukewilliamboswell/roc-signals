import PortWire
import WebServiceWire

## The accumulator and catalogue work behind Port's public derivation format.
## Collecting and adding declarations stay in this unexposed namespace, so no
## member of an app-facing type grants catalogue mutation.
PortRegistry := [].{

	## How a subscription's messages wait for their turns while the app is
	## busy: `Latest` keeps only the newest undelivered message, for a value
	## whose newest state is all that matters; `Every(n)` keeps up to `n`
	## (1 to 1024) in order, and the JavaScript's `emit` is refused beyond them.
	Delivery : [Latest, Every(U32)]

	## A port the program declares (`Program.with_ports`): its name and its
	## shape. The runtime checks the page's handlers against these before it
	## mounts, and the engine checks every request against them.
	Registration :: { name : Str, kind : U8, delivery : U8, bound : U32 }

	## The declaration of the port `name` as a command, a call or a
	## subscription with its delivery policy.
	declaration : Str, [Command, Call, Subscription(Delivery)] -> Registration
	declaration = |name, shape| match shape {
		Command => { name, kind: 1, delivery: 0, bound: 0 }
		Call => { name, kind: 2, delivery: 0, bound: 0 }
		Subscription(Every(n)) => { name, kind: 3, delivery: 1, bound: n }
		Subscription(Latest) => { name, kind: 3, delivery: 2, bound: 1 }
	}

	## For test platforms and harnesses: the rules `with_ports` enforces, as
	## a value: the declarations, or the contract diagnostic for more than 64
	## ports, a name declared twice, a name that is empty or longer than 128
	## bytes, or an `Every` bound outside 1 to 1024.
	validate : List(Registration) -> Try(List(Registration), Str)
	validate = |decls| {
		var $seen = []
		for d in decls {
			name = d.name
			if $seen.len() >= 64 {
				return Err("contract: a program declares more than ${(64.U64).to_str()} ports (port \"${name}\" is over the bound)")
			}
			if name.is_empty() or name.count_utf8_bytes() > 128 {
				return Err("contract: a program declares a port named \"${name}\"; a port name is 1 to ${(128.U64).to_str()} bytes")
			}
			if $seen.contains(name) {
				return Err("contract: port \"${name}\" is declared twice")
			}
			if d.delivery == 1 and (d.bound < 1 or d.bound > 1024) {
				return Err("contract: port \"${name}\" delivers Every(${d.bound.to_str()}); a subscription keeps 1 to ${(1024.U64).to_str()} undelivered messages")
			}
			$seen = $seen.append(name)
		}
		Ok(decls)
	}

	## Registration lookup and its encoded declaration section come from one catalogue.
	Registry : { registrations : List(Registration), bytes : List(U8) }

	## Build both the catalogue and the immutable declaration section while
	## composing the program. A runtime turn never rebuilds the catalogue.
	registry : List(Registration) -> Try(Registry, Str)
	registry = |registrations| {
		checked = PortRegistry.validate(registrations)?
		base = WebServiceWire.put_u32([], checked.len().to_u32_wrap())
		bytes = checked.fold(base, |output, declared| WebServiceWire.put_u32(WebServiceWire.put_str(output, declared.name).append(declared.kind).append(declared.delivery), declared.bound))
		Ok({ registrations: checked, bytes })
	}

	## Enforce the declared port shape at the service's construction site.
	check : Registry, { kind : U16, payload : List(U8) } -> Try({}, Str)
	check = |held, { kind, payload }| {
		expected = match kind {
			9 => 2.U8
			10 => 3
			107 | 108 => 1
			_ => return Ok({})
		}
		name = PortWire.read_name(payload)?
		match held.registrations.find_first(|declared| declared.name == name) {
			Ok(port) if port.kind == expected => Ok({})
			Ok(port) => Err("port ${Str.inspect(name)} is declared as ${shape_name(port.kind)} but used as ${shape_name(expected)}")
			Err(_) => Err("port ${Str.inspect(name)} is not declared; add it to its module's record of ports")
		}
	}

	## The state passed through a derived record of ports. Applications name
	## this type only in derivation signatures; Port.registrations starts it.
	Walk :: { declarations : List(Registration), path : Str }

	## Thread the accumulator through every derived field while preserving
	## the full path for a rejection in a nested record.
	record : Walk, U64, (Walk, (Walk, Str, (Walk -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)) -> Try(Walk, err)
	record = |walk, _count, write_fields| {
		parent = walk.path
		write_fields(
			walk,
			|current, name, write_value| {
				path = if (parent.is_empty()) name else "${parent}.${name}"
				next = write_value(Walk.{ declarations: current.declarations, path })?
				Ok(Walk.{ declarations: next.declarations, path: parent })
			},
		)
	}

	## Add the declaration read from an existing port. This namespace is not
	## exposed by the platform; public format hooks cannot mint or rename it.
	append : Walk, Registration -> Walk
	append = |{ declarations, path }, registered| Walk.{ declarations: declarations.append(registered), path }

	## Derive all declarations, then check the bounded catalogue as a value.
	## Port's public boundary raises the diagnostic; pure tests inspect it here.
	collect : ports, registering -> Try(List(Registration), Str)
		where [ports.encoder_for : registering -> (ports, Walk -> Try(Walk, []))]
	collect = |ports, registering| {
		Shape : ports
		encode = Shape.encoder_for(registering)
		match encode(ports, Walk.{ declarations: [], path: "" }) {
			Ok(walk) => PortRegistry.validate(walk.declarations)
		}
	}

	## Reject ordinary data at the path the format is visiting. This stays
	## internal; a public format hook can only report on its supplied walk.
	reject : Walk -> a
	reject = |walk| crash "contract: Port.registrations: field \"${walk.path}\" is not a port; a record of ports holds Port.Command, Port.Call, Port.Subscription or records of them"
}

shape_name : U8 -> Str
shape_name = |kind| match kind {
	1 => "a command"
	2 => "a call"
	_ => "a subscription"
}

## The 64th port and the maximum Every bound are admitted. Adding a port
## past the catalogue bound identifies the extra declaration.
expect {
	declared = (0.U64).until(64).fold([], |ports, index| ports.append(PortRegistry.declaration("p${index.to_str()}", Subscription(Every(1024)))))
	PortRegistry.validate(declared).is_ok() and
		PortRegistry.validate(declared.append(PortRegistry.declaration("extra", Call))).map_ok(|_| {}) == Err("contract: a program declares more than 64 ports (port \"extra\" is over the bound)")
}
