import FileInternal

## The body behind PortJson's opaque reader cursor, in a module the
## platform does not expose, so an application can neither name it nor
## build a cursor from one. `PortJson.State` boxes it to keep the name set
## uniquely held (https://github.com/roc-lang/roc/issues/13196).
PortJsonBody := [].{

	## The reader's cursor, attachment lists, container depth, null-record
	## flag and only the decoded names of its currently open dictionaries.
	State := { text : List(U8), pos : U64, blobs : List(List(U8)), files : List(FileInternal.File), depth : U64, null_record : Bool, dicts : DictKeys }

	## Only dictionaries push a frame. Recording a key edits the innermost
	## set without touching the boxed outer frames; records, arrays and tags
	## move them unchanged. Retained decoded names occupy at most the input's
	## key bytes, and at most 512 dictionaries can be open. Closing one releases
	## its set; any error drops every remaining frame with the cursor.
	DictKeys := [Outside, Inside({ names : Set(Str), outer : Box(DictKeys) })]
}
