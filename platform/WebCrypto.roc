import engine.EngineHost
import engine.Engine
import WebServiceWire

## Cryptography through the ordinary effect channel. The browser keeps keys
## non-extractable; Roc owns parameters, envelopes and the decision to unlock.
## Use these asks in effect sites. Every operation is scoped: disposing its
## site or superseding its input discards the answer. Browser work already
## running may continue, within the platform's operation bound.
WebCrypto := [].{

	## A non-extractable AES-256-GCM key. Keep it in a cell or local state
	## while unlocked; releasing its last Roc reference releases the browser
	## key. Other values holding it, such as a resource's answer, keep it alive.
	## Keys cannot be serialized, exported, sent to a port or sent to a worker.
	Key :: EngineHost.HostHandle.{

		## Both values refer to the same browser key.
		is_eq : Key, Key -> Bool
		is_eq = |Key.(left), Key.(right)| left.is_eq(right)

		## Inspecting a key reveals no handle token or key material.
		to_inspect : Key -> Str
		to_inspect = |_| "<WebCrypto.Key>"
	}

	## Closed SHA-2 choices for hashing bytes.
	Hash : [Sha256, Sha384, Sha512]

	## Why a cryptographic request failed. InvalidParameters covers a salt
	## shorter than 16 bytes, zero iterations, an IV other than 12 bytes or
	## ciphertext shorter than its 16-byte authentication tag.
	## TooLarge covers the deployment's byte or iteration ceiling. Refused
	## covers the in-flight bound, key slots and pending or running operations,
	## including canceled operations whose browser promises have not settled.
	## Unavailable means secure browser cryptography is absent. NotAuthentic
	## means GCM authentication failed; no plaintext is delivered. Failed is
	## another failure reported by the cryptography service.
	Error : [Unavailable, TooLarge, InvalidParameters, NotAuthentic, Refused, Failed]

	## The PBKDF2-HMAC parameters that derive an AES-256-GCM key. Generate a
	## fresh salt with random_bytes when creating an envelope, save it beside
	## the ciphertext, and use the same parameters when unlocking. Passwords
	## are exact UTF-8, without normalization. Iterations are required: choose
	## a cost for the application; mount limits cap it rather than choosing it.
	DeriveProps := {
		password : Str,
		salt : List(U8),
		iterations : U32,
		hash : [Sha256, Sha512] ?? Sha256,
	}

	## Bytes to seal and additional authenticated data, such as a project id.
	## Associated data is authenticated but is not included in the ciphertext.
	EncryptProps := { plaintext : List(U8), associated : List(U8) ?? [] }

	## One AES-256-GCM envelope fragment: a 12-byte IV and ciphertext with its
	## appended 128-bit tag. Keep the salt and KDF parameters in your envelope.
	Sealed : { iv : List(U8), ciphertext : List(U8) }

	## A saved sealed fragment and the exact associated data used at encryption.
	DecryptProps := { iv : List(U8), ciphertext : List(U8), associated : List(U8) ?? [] }

	## Ask for cryptographically secure bytes, independently of the boot seed.
	## Zero is valid and reads no entropy. A request beyond maxCryptoBytes
	## answers TooLarge; unavailable secure entropy answers Unavailable.
	random_bytes : U64 -> Engine.Ask(List(U8), Error)
	random_bytes = |count| ask({ handles: [], local: if (count > limit) Refused([2]) else None, encode: || put_u64([1], count) }, read_bytes)

	## Derive one non-extractable AES-256-GCM key with PBKDF2-HMAC. A key is an
	## ordinary value: put it in a cell while unlocked and remove it to lock.
	## Salt must have at least 16 bytes and iterations must be positive, else
	## InvalidParameters. Combined password/salt bytes beyond maxCryptoBytes,
	## or iterations beyond maxCryptoIterations, answer TooLarge. An instance
	## already holding 64 keys answers Refused for another derivation.
	derive_key : DeriveProps -> Engine.Ask(Key, Error)
	derive_key = |DeriveProps.({ password, salt, iterations, hash })| {
		length = password.count_utf8_bytes()
		local = if length > limit or salt.len() > limit - length {
			Refused([2])
		} else if iterations == 0 or salt.len() < 16 {
			Refused([3])
		} else if iterations > 10000000 {
			Refused([2])
		} else None
		encode = || put_bytes(WebServiceWire.put_str(WebServiceWire.put_u32([2, if (hash == Sha256) 1 else 3], iterations), password), salt)
		ask({ handles: [], local, encode }, read_key)
	}

	## Seal bytes with a fresh secure 96-bit IV chosen by the platform for
	## every operation. There is no caller-supplied encryption IV to reuse.
	## Plaintext and associated data together, plus the 16-byte authentication
	## tag, must fit maxCryptoBytes, else TooLarge. The returned ciphertext
	## includes that tag; keep its IV alongside it in the saved envelope.
	encrypt : Key, EncryptProps -> Engine.Ask(Sealed, Error)
	encrypt = |Key.(key), EncryptProps.({ plaintext, associated })| {
		local = if (plaintext.len() > limit - 16 or associated.len() > limit - 16 - plaintext.len()) Refused([2]) else None
		ask({ handles: [key], local, encode: || put_bytes(put_bytes([3], plaintext), associated) }, read_sealed)
	}

	## Authenticate before returning any plaintext. Wrong passwords, changed
	## ciphertext and changed associated data answer NotAuthentic alike.
	## A non-12-byte IV or ciphertext shorter than 16 bytes answers
	## InvalidParameters. Ciphertext and associated data together must fit
	## maxCryptoBytes, else TooLarge. An empty plaintext is valid.
	decrypt : Key, DecryptProps -> Engine.Ask(List(U8), Error)
	decrypt = |Key.(key), DecryptProps.({ iv, ciphertext, associated })| {
		local = if iv.len() != 12 or ciphertext.len() < 16 {
			Refused([3])
		} else if ciphertext.len() > limit or associated.len() > limit - ciphertext.len() {
			Refused([2])
		} else None
		ask({ handles: [key], local, encode: || put_bytes(put_bytes(put_bytes([4], iv), ciphertext), associated) }, read_bytes)
	}

	## Hash bytes with the chosen SHA-2 algorithm. For a file already behind a
	## handle use File.sha256 to avoid reading its bytes into Roc. Input beyond
	## maxCryptoBytes answers TooLarge; the fixed digest output is excluded
	## from that ceiling, so hashing empty bytes is legal at a zero ceiling.
	digest : Hash, List(U8) -> Engine.Ask(List(U8), Error)
	digest = |hash, bytes| ask({ handles: [], local: if (bytes.len() > limit) Refused([2]) else None, encode: || put_bytes([5, hash_code(hash)], bytes) }, read_bytes)
}

limit : U64
limit = 67108864

hash_code : [Sha256, Sha384, Sha512] -> U8
hash_code = |hash| match hash {
	Sha256 => 1
	Sha384 => 2
	Sha512 => 3
}

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |bytes, number| WebServiceWire.put_u32(WebServiceWire.put_u32(bytes, number.to_u32_wrap()), number.shr_wrap(32).to_u32_wrap())

put_bytes : List(U8), List(U8) -> List(U8)
put_bytes = |head, bytes| {
	framed = WebServiceWire.put_u32(head, bytes.len().to_u32_wrap())
	if (bytes.is_empty()) framed else framed.concat(bytes)
}

ask : { handles : List(EngineHost.HostHandle), local : [None, Refused(List(U8))], encode : (() -> List(U8)) }, (EngineHost.ServiceOutcome -> Try(output, WebCrypto.Error)) -> Engine.Ask(output, WebCrypto.Error)
ask = |{ handles, local, encode }, read| EngineHost.service_ask(
	{
		kind: 21,
		payload: if (local == None) encode() else [],
		handles,
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
		local_refusal: local,
	},
	read,
)

read_bytes : EngineHost.ServiceOutcome -> Try(List(U8), WebCrypto.Error)
read_bytes = |result| match result {
	Answered({ tag: 28, payload, handles: [] }) => Ok(payload)
	_ => Err(read_failure(result))
}

read_key : EngineHost.ServiceOutcome -> Try(WebCrypto.Key, WebCrypto.Error)
read_key = |result| match result {
	Answered({ tag: 27, payload: [], handles: [handle] }) if handle.token().shr_wrap(16).to_u8_wrap() == 2 => Ok(WebCrypto.Key.(handle))
	_ => Err(read_failure(result))
}

read_sealed : EngineHost.ServiceOutcome -> Try(WebCrypto.Sealed, WebCrypto.Error)
read_sealed = |result| match result {
	Answered({ tag: 29, payload, handles: [] }) if payload.len() >= 28 => Ok({ iv: payload.take_first(12), ciphertext: payload.drop_first(12) })
	_ => Err(read_failure(result))
}

read_failure : EngineHost.ServiceOutcome -> WebCrypto.Error
read_failure = |result| {
	code = match result {
		Refused => 5
		Answered({ tag: 30, payload: [reason], handles: [] }) | LocalRefused([reason]) => reason
		_ => crash "contract: a crypto operation received a result of another kind"
	}
	match code {
		1 => Unavailable
		2 => TooLarge
		3 => InvalidParameters
		4 => NotAuthentic
		5 => Refused
		6 => Failed
		_ => crash "contract: unknown crypto failure reason"
	}
}

## A hash ask preserves the selected algorithm and the exact input bytes.
expect match WebCrypto.digest(Sha384, [0, 255]).sent() {
	ServiceRequest(request) => request.kind() == 21 and request.payload() == [5, 2, 2, 0, 0, 0, 0, 255]
	_ => False
}

## Randomness is an explicit request, including the legal empty request.
expect match WebCrypto.random_bytes(0).sent() {
	ServiceRequest(request) => request.kind() == 21 and request.payload() == [1, 0, 0, 0, 0, 0, 0, 0, 0]
	_ => False
}

## Authentication and admission failures remain distinguishable typed values.
expect [read_bytes(Answered({ tag: 30, payload: [4], handles: [] })), read_bytes(Refused)] == [Err(NotAuthentic), Err(Refused)]
