## Text in a buffer of bytes.
##
## TODO compiler: this entire module exists only as a Roc 0.1.0 Boxy
## performance workaround (`design.md`, compiler limitations:
## roc-lang/roc#12886 for ranges; inline `Str.to_utf8`/iterator allocation).
## Inline `bytes.concat(text.to_utf8())` at its callers (`engine/Core.roc`,
## `engine/WireCodec.roc`), remove `Text.roc` from `scripts/src/Release.roc`,
## and delete this module once `mount-cost` and `turn-cost` pass in every
## lowering without it.
Text := [].{

	## Append `text`'s UTF-8 bytes to `bytes` without allocating a list or
	## iterator for short inline strings.
	##
	## Long strings share their bytes through `to_utf8`; short strings (up to
	## `longest_inline` bytes on 64-bit targets, 11 bytes on Wasm32) lie inline,
	## so `to_utf8` would copy them into a new list. Callers write the length
	## first so a long string appended to an empty buffer keeps capacity.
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
