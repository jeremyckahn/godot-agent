@tool
extends RefCounted
## Incremental Server-Sent Events parser. [method feed] returns the `data` payloads
## completed by each chunk.

const LineBuffer := preload("line_buffer.gd")

var _lines := LineBuffer.new()
var _data := PackedStringArray()


func feed(chunk: PackedByteArray) -> PackedStringArray:
	return _process_lines(_lines.feed(chunk))


func flush() -> PackedStringArray:
	var out := _process_lines(_lines.flush())
	if not _data.is_empty():
		out.append("\n".join(_data))
		_data.clear()
	return out


func _process_lines(lines: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	for line in lines:
		if line.is_empty():
			if not _data.is_empty():
				out.append("\n".join(_data))
				_data.clear()
		elif line.begins_with("data:"):
			var value := line.substr(5)
			_data.append(value.substr(1) if value.begins_with(" ") else value)
		# Comments (":"), "event:", "id:" and "retry:" carry nothing we need: every
		# supported API repeats the event type inside the JSON payload.
	return out
