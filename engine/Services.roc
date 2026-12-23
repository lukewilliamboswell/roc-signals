## The platform's opaque handles and the data driven by a service request.
Services := [].{

	## Owns one reference to a resource in a platform's typed handle heap.
	## The host mints it and sees the last reference leave through dealloc.
	HostHandle :: Box(U64).{

		## The token carried on a command. The platform validates its heap kind.
		token : HostHandle -> U64
		token = |HostHandle.(held)| Box.unbox(held)

		## Compare the complete token, including its generation.
		is_eq : HostHandle, HostHandle -> Bool
		is_eq = |left, right| left.token() == right.token()
	}

	## Take ownership of a box minted by the platform host.
	from_box : Box(U64) -> HostHandle
	from_box = |held| HostHandle.(held)

	## Move ownership of the underlying box through a platform ABI.
	into_box : HostHandle -> Box(U64)
	into_box = |HostHandle.(held)| held

	## How a request lives in the effect channel. A nonzero exclusive key is
	## an instance-wide lease held while the request is in flight. A request with
	## `Parts` has any number of answers and ends by itself with the last, such as
	## one for the digests of many files, so it has a slot like any other and waits
	## for one when it is posted. A `Subscription` can go on for good.
	Policy : {
		dispose : [Cancel, Keep],
		supersede : [Cancel, Forbid],
		keep_current : [Allow, Forbid],
		delivery : [OneShot, Parts, Subscription, OneShotWithProgress],
		exclusive : U64,
	}

	## The platform's deployment limit applied to a request's plain bytes.
	## It returns a refusal in the same vocabulary as the request builder.
	Budget : { kind : U16, payload : List(U8) } -> [None, Refused(List(U8))]

	## One platform-framed service message: tag, payload bytes and owned handles.
	Frame : { tag : U16, payload : List(U8), handles : List(HostHandle) }

	## A non-final frame delivered while a request stays live.
	Update : Frame

	## The platform's answer, non-final update, and the engine's pre-admission outcomes.
	Outcome : [Answered(Frame), Update(Frame), LocalRefused(List(U8)), Busy, Refused]

	## The service command's kind, exact payload and owned handle references.
	CommandData : { kind : U16, payload : List(U8), handles : List(HostHandle) }

	## The encoded service request and the policy the engine applies before admission.
	RequestData : { kind : U16, payload : List(U8), handles : List(HostHandle), policy : Policy, local_refusal : [None, Refused(List(U8))] }

	## Data sent by a typed platform ask. The handles stay private.
	Request :: RequestData.{

		## Compare service operands, handle identities and delivery policy.
		is_eq : _

		## Inspect the service number the platform assigned.
		kind : Request -> U16
		kind = |Request.(data)| data.kind

		## Inspect the bytes the platform would send after admission.
		payload : Request -> List(U8)
		payload = |Request.(data)| data.payload
	}

	## A command built by a platform service. It has no result or in-flight slot.
	Command :: CommandData.{

		## Compare service operands and handle identities.
		is_eq : _
	}

	## Carries a platform outcome between the effect channel and the typed reader.
	Result :: Outcome.{

		## Compare service outcomes, including any returned handle identities.
		is_eq : _
	}

	## Retain the encoded request with its admission and lifetime policy.
	request : RequestData -> Request
	request = |data| Request.(data)

	## Read the request's payload, handles and policy at the service boundary.
	request_data : Request -> RequestData
	request_data = |Request.(data)| data

	## Hold the operands and handles for a service that expects no answer.
	command : CommandData -> Command
	command = |data| Command.(data)

	## Read the operands and handles when encoding the command batch.
	command_data : Command -> CommandData
	command_data = |Command.(data)| data

	## Wrap an outcome for ordinary effect routing to its owning scope.
	result : Outcome -> Result
	result = |value| Result.(value)

	## Give the retained platform reader the routed outcome and any returned handles.
	outcome : Result -> Outcome
	outcome = |Result.(value)| value

	## Read the fixed service envelope once before routing. The platform's
	## retained reader alone interprets the payload and the handles' kinds.
	read_answer : List(U8), List(HostHandle) -> Try({ ended : Bool, answer : Frame }, [BadHeader, BadCount, BadLength])
	read_answer = |record, handles| match record {
		[32, final, tag_lo, tag_hi, h0, h1, h2, h3, n0, n1, n2, n3, ..] if final <= 1 => {
			if le32(h0, h1, h2, h3) != handles.len() {
				Err(BadCount)
			} else if le32(n0, n1, n2, n3) != record.len() - 12 {
				Err(BadLength)
			} else {
				Ok({ ended: final == 1, answer: { tag: tag_lo.to_u16() + tag_hi.to_u16().shl_wrap(8), payload: record.drop_first(12), handles } })
			}
		}
		_ => Err(BadHeader)
	}

	## Check a site's delivery policy before testing any admission bound.
	site_problem : [Latest, Current], Policy -> [Allowed, SupersedeForbidden, CurrentForbidden, CurrentRepeated]
	site_problem = |site, policy| match site {
		Latest if policy.supersede == Forbid => SupersedeForbidden
		Current if policy.keep_current == Forbid => CurrentForbidden
		Current if policy.delivery == Subscription or policy.delivery == Parts => CurrentRepeated
		_ => Allowed
	}
}

le32 : U8, U8, U8, U8 -> U64
le32 = |a, b, c, d| a.to_u64() + b.to_u64().shl_wrap(8) + c.to_u64().shl_wrap(16) + d.to_u64().shl_wrap(24)

## Reading a service envelope consumes its complete framing and preserves
## the staged handles' order.
expect {
	handle = Services.from_box(Box.box(101.U64))
	{ ended, answer } = Services.read_answer([32, 1, 2, 1, 1, 0, 0, 0, 3, 0, 0, 0, 4, 5, 6], [handle])?
	{ ended, tag: answer.tag, payload: answer.payload, tokens: answer.handles.map(Services.HostHandle.token) } == { ended: True, tag: 258, payload: [4, 5, 6], tokens: [101] }
}

## An unknown flag, an incomplete envelope, the wrong handle count and
## either a missing or trailing payload byte are framing errors.
expect {
	valid = [32, 0, 2, 0, 0, 0, 0, 0, 1, 0, 0, 0, 42]
	handle = Services.from_box(Box.box(101.U64))
	[
		Services.read_answer(valid.set(1, 2)?, []).is_err(),
		Services.read_answer(valid.take_first(11), []).is_err(),
		Services.read_answer(valid, [handle]).is_err(),
		Services.read_answer(valid.drop_last(1), []).is_err(),
		Services.read_answer(valid.append(0), []).is_err(),
	] == [True, True, True, True, True]
}

## Non-final envelopes decode with ended == False and round-trip through
## Services.Update alongside Answered, preserving tag, bytes and handles.
expect {
	handle = Services.from_box(Box.box(202.U64))
	{ ended, answer } = Services.read_answer([32, 0, 7, 0, 1, 0, 0, 0, 2, 0, 0, 0, 9, 10], [handle])?
	update_outcome = Services.outcome(Services.result(Update(answer)))
	answered_outcome = Services.outcome(Services.result(Answered(answer)))
	!ended and update_outcome == Update(answer) and answered_outcome == Answered(answer) and update_outcome != answered_outcome
}
