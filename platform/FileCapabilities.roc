## The Web's file-capabilities boot section, also used by the
## environment result and the engine's platform service budget.
FileCapabilities := [].{

	## The Web boot section carrying file-service deployment limits.
	section : U8
	section = 15

	## The deployment cap on inline save data. The structural ceiling also
	## lets a request reject a larger list before constructing its payload.
	maximum : U64
	maximum = 67108864

	## Whether the host can save in place and how much it lets a save transfer.
	Config : { save_in_place : Bool, max_save_bytes : U64 }

	## The file-service limits used when a host supplies no boot bytes.
	defaults : Config
	defaults = { save_in_place: False, max_save_bytes: 8388608 }

	## Decode section 15's complete body. An absent section's meaning is
	## decided by the boot decoder, separate from an invalid section.
	decode : List(U8) -> Try(Config, Str)
	decode = |body| match body {
		[capability, a, b, c, d] if capability <= 1 => {
			limit = a.to_u64() + b.to_u64().shl_wrap(8) + c.to_u64().shl_wrap(16) + d.to_u64().shl_wrap(24)
			if (limit > FileCapabilities.maximum)
				Err("file-capabilities max_save_bytes exceeds 64 MiB")
			else
				Ok({ save_in_place: capability == 1, max_save_bytes: limit })
		}
		_ => Err("file-capabilities must carry a 0/1 flag and u32 byte limit")
	}

	## Encode the validated environment facts for platform spec fixtures.
	encode : Config -> List(U8)
	encode = |{ save_in_place, max_save_bytes }| {
		if max_save_bytes > FileCapabilities.maximum {
			crash "contract: file-capabilities max_save_bytes exceeds 64 MiB"
		}
		[
			if (save_in_place) 1 else 0,
			max_save_bytes.to_u8_wrap(),
			max_save_bytes.shr_zf_wrap(8).to_u8_wrap(),
			max_save_bytes.shr_zf_wrap(16).to_u8_wrap(),
			max_save_bytes.shr_zf_wrap(24).to_u8_wrap(),
		]
	}
}

## The file-capabilities record preserves the supported limits and rejects
## trailing data and a structurally impossible limit.
expect {
	cap = { save_in_place: True, max_save_bytes: 65536 }
	bytes = FileCapabilities.encode(cap)
	[
		FileCapabilities.decode(bytes) == Ok(cap),
		FileCapabilities.decode(bytes.append(0)).is_err(),
		FileCapabilities.decode([0, 1, 0, 0, 4]).is_err(),
	] == [True, True, True]
}
