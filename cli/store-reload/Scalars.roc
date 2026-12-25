## Scalar encodings for the development Store transfer.
Scalars := [].{
	Input : [Describe, Read(Str), End]
	Error : [Kind(Str), Invalid]

	format : Format
	format = Format.{}

	Format :: {}.{
		encode_u32 : U32, Str -> Try(Str, [])
		encode_u32 = |value, _| Ok(value.to_str())

		encode_str : Str, Str -> Try(Str, [])
		encode_str = |text, _| Ok(text)

		encode_bool : Bool, Str -> Try(Str, [])
		encode_bool = |value, _| Ok(if (value) "true" else "false")

		parse_u32 : Format, Input -> Try({ value : U32, rest : Input }, Error)
		parse_u32 = |_, input| match input {
			Describe => Err(Kind("u32"))
			Read(text) => U32.from_str(text).map_ok(|value| { value, rest: End }).map_err(|_| Invalid)
			End => Err(Invalid)
		}

		parse_str : Format, Input -> Try({ value : Str, rest : Input }, Error)
		parse_str = |_, input| match input {
			Describe => Err(Kind("str"))
			Read(text) => Ok({ value: text, rest: End })
			End => Err(Invalid)
		}

		parse_bool : Format, Input -> Try({ value : Bool, rest : Input }, Error)
		parse_bool = |_, input| match input {
			Describe => Err(Kind("bool"))
			Read("true") => Ok({ value: True, rest: End })
			Read("false") => Ok({ value: False, rest: End })
			_ => Err(Invalid)
		}
	}
}
