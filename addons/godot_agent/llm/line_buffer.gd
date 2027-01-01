@tool
extends RefCounted
## Splits a byte stream into UTF-8 lines. Works on bytes so multi-byte characters
## that straddle network chunks are never corrupted.

var _buffer := PackedByteArray()


func feed(chunk: PackedByteArray) -> PackedStringArray:
	var lines := PackedStringArray()
	_buffer.append_array(chunk)
	var start := 0
	while true:
		var end := _buffer.find(10, start)
		if end < 0:
			break
		lines.append(_decode(start, end))
		start = end + 1
	if start > 0:
		_buffer = _buffer.slice(start)
	return lines


## Returns whatever is left when the stream ends without a trailing newline.
func flush() -> PackedStringArray:
	if _buffer.is_empty():
		return PackedStringArray()
	var line := _decode(0, _buffer.size())
	_buffer.clear()
	return PackedStringArray([line])


func _decode(from: int, to: int) -> String:
	if to > from and _buffer[to - 1] == 13:
		to -= 1
	return _buffer.slice(from, to).get_string_from_utf8()
