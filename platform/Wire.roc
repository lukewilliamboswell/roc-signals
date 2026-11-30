import engine.Wire as SharedWire
import engine.FileWire
import engine.WorkerCodec

## The Web platform’s Wire API forwards to the shared engine package.
Wire := [].{

	## Types that can cross between instances, with derived or handwritten
	## codecs. Functions and absent codecs are compile errors.
	a.Sendable :
		where [
			a.encoder_for : WorkerCodec.Format -> (a, WorkerCodec.Enc(FileWire.Scope) -> Try(WorkerCodec.Enc(FileWire.Scope), [])),
			a.parser_for : WorkerCodec.Format -> (WorkerCodec.State(FileWire.Scope) -> Try({ value : a, rest : WorkerCodec.State(FileWire.Scope) }, WorkerCodec.Error)),
		]

	## A bulk byte string, written and read as one block. Decoding may share
	## the input buffer. An empty Bytes is a CBOR byte string; an ordinary
	## empty derived list is an array, so the two types are distinct at empty.
	Bytes : SharedWire.Bytes

}
