## Text in a buffer of bytes.
Text := [].{

	## Add the bytes of a text to a buffer, with no list or iterator of its own.
	## A long text shares its bytes with the list that `to_utf8` gives. A short
	## one lies in the string itself, and `to_utf8` would copy it into a new list.
	## Write the length first, as each caller does: a long text added to an empty
	## buffer gives a list without room for more.
	append : List(U8), Str -> List(U8)
	append = |bytes, text|
		if text.count_utf8_bytes() > longest_inline {
			bytes.concat(text.to_utf8())
		} else {
			Json.append_json_string_bytes(bytes, text)
		}
}

## A string of up to 23 bytes needs no allocation on a 64-bit target.
longest_inline : U64
longest_inline = 23

expect {
	long = "a text of more than twenty-three bytes: 鹏 🐦"
	texts = ["", "\"", "\\", "\n", "\r", "\t", "\u(0)", "鹏", "22 bytes in this text.", "23 bytes in this text!!", "24 bytes in this text!!!", long, long.drop_first_bytes(7) ?? "", long.drop_first_bytes(40) ?? ""]
	texts.all(|text| Text.append([7, 8], text) == [7, 8].concat(text.to_utf8()))
}
