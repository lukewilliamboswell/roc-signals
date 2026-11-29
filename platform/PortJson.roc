import engine.PortJson as SharedPortJson
import Engine

## The Web platform’s PortJson API forwards to the shared engine package.
PortJson := [].{

	## Why a message did not decode. Offsets count bytes of the JSON text.
	##
	## - `Syntax(at)`: the text is not JSON there.
	## - `Expected(what, at)`: JSON of another kind than the type needs.
	## - `OutOfRange(at)`: a number outside its type's range, a fraction where
	##   an integer belongs, or an integer JavaScript cannot hold exactly.
	## - `UnknownTag(name)`: a tag the type does not have.
	## - `MissingRequiredField(name)`: a required record field is absent.
	## - `NoSuchBlob(n)`: a bytes marker names a blob the message does not
	##   carry.
	## - `NoSuchFile(n)`: a file marker names a file the message does not
	##   carry.
	## - `TooDeep`: containers nested more than 512 deep.
	## - `Trailing(at)`: text after the value.
	Error : SharedPortJson.Error

	## A message: the JSON text, the blobs its bytes markers index and the
	## files its file markers index. It is `Engine.PortMessage`.
	Message : SharedPortJson.Message

	## A type whose values can be sent to and received from JavaScript:
	## everything derivation covers, and nominal types that declare
	## `parser_for : _` and `encoder_for : _`. Functions, `Try` (other than an
	## optional record field), and dictionaries keyed by records, tuples or
	## tags with payloads are excluded, and the compiler reports the use that
	## needs them.
	a.Sendable :
		where [
			a.encoder_for : Format -> (a, Out -> Try(Out, [])),
			a.parser_for : Format -> (State -> Try({ value : a, rest : State }, Error)),
		]

	## Encode a value as a message, or refuse one whose containers (lists,
	## sets, tuples, records, dictionaries and tags with a payload) nest
	## more than 512 deep with `TooDeep`, the bound `decode` keeps. The bound
	## holds for every codec, since an encoder reaches the output only
	## through the format's hooks (`Out` is opaque); every message a derived
	## codec makes decodes, while a handwritten one that calls the hooks out
	## of turn can write text the page's `JSON.parse` refuses, which the
	## runtime contains as the port's failure. Equal values encode to equal text,
	## with two exceptions the compiler gives a format no way to close: a
	## `Set` is written in its iteration order, and a dictionary's blobs are
	## numbered in the order its entries were visited.
	encode : a -> Try(Message, [TooDeep]) where [a.Sendable]
	encode = SharedPortJson.encode

	## Decode a message as a value of the type the caller expects. The text
	## must hold exactly one value, with nothing but whitespace after it.
	## Decoded `Wire.Bytes` share the blob they name instead of copying it.
	decode : Message -> Try(a, Error) where [a.Sendable]
	decode = SharedPortJson.decode

	## A sentence for an `Error`, for diagnostics and for the typed port
	## layer's `Undecodable` text.
	describe : Error -> Str
	describe = SharedPortJson.describe

	## The encoder's output, opaque so an application's handwritten encoder
	## can only pass it on through the format's hooks: it cannot write text
	## the hooks did not, or reset the nesting count that makes `encode`
	## refuse a value nested past `max_depth`. It wraps a transparent body
	## from the unexposed `PortJsonBody`, as `WorkerCodec.Enc` wraps one,
	## because an opaque record holding a file loses its unique hold on its
	## lists (https://github.com/roc-lang/roc/issues/13081).
	Out : SharedPortJson.Out

	## A cursor passed between a message type's parsing hooks. A handwritten
	## parser passes on the next cursor returned by its format's hooks; it
	## cannot construct one or reset the decoder's position and limits.
	State : SharedPortJson.State

	## The format marker the compiler dispatches on. Its methods are the
	## derivation hooks; applications call `encode` and `decode` instead.
	Format : SharedPortJson.Format

	## A dictionary being encoded, opaque as `Out` is and for the same
	## reasons: an application's encoder passes it on through the format's
	## hooks and cannot build one.
	Entries : SharedPortJson.Entries

}
