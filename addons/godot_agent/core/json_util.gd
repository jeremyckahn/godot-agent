@tool
extends RefCounted
## JSON helpers that work around two practical problems:
## Godot parses every JSON number as float (which strict APIs reject when it is
## echoed back as `1.0`), and local models often emit slightly invalid JSON.


static var _control_characters := RegEx.create_from_string("[\\x01-\\x08\\x0b\\x0c\\x0e-\\x1f]")


## Serializes [param value], writing integral floats as integers and keeping key order.
static func stringify(value: Variant, indent := "") -> String:
	var out := JSON.stringify(normalize(value), indent, false, true)
	# Godot leaves most control characters as they are, which is not valid JSON. Terminal
	# colors in the output of a program are enough to make a server reject the request.
	var found := _control_characters.search(out)
	while found:
		out = out.replace(found.get_string(), "\\u%04x" % found.get_string().unicode_at(0))
		found = _control_characters.search(out, found.get_start())
	return out


static func has_control_characters(text: String) -> bool:
	return _control_characters.search(text) != null


static func normalize(value: Variant) -> Variant:
	match typeof(value):
		TYPE_FLOAT:
			if is_nan(value) or is_inf(value):
				return null
			if value == floorf(value) and absf(value) < 9.0e15:
				return int(value)
			return value
		TYPE_DICTIONARY:
			var out := {}
			for key in value:
				out[normalize(str(key))] = normalize(value[key])
			return out
		TYPE_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, \
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY:
			var arr := []
			for item in value:
				arr.append(normalize(item))
			return arr
		TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH:
			# Godot writes a vertical tab as \v, an escape that JSON does not have.
			return str(value).replace("\u000b", "\n")
	return value


## Strict parse without printing errors. Returns {ok, value, error}.
static func parse(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return {"ok": false, "value": null, "error": "%s (line %d)" % [json.get_error_message(), json.get_error_line() + 1]}
	return {"ok": true, "value": json.data, "error": ""}


## Parses a JSON object, repairing mistakes that are common in model output: code
## fences, raw newlines inside strings, trailing commas, Python literals and text
## around the object. Truncated input is *not* completed, since guessing the end of
## a file body would silently corrupt it.
static func parse_object_lenient(text: String) -> Dictionary:
	var trimmed := text.strip_edges()
	if trimmed.is_empty():
		return {"ok": true, "value": {}, "error": ""}
	var first := parse(trimmed)
	if first.ok:
		if first.value is Dictionary:
			return first
		# Some servers double-encode arguments as a JSON string.
		if first.value is String:
			var inner := parse(first.value)
			if inner.ok and inner.value is Dictionary:
				return inner
		if first.value == null:
			return {"ok": true, "value": {}, "error": ""}
		return {"ok": false, "value": null, "error": "Expected a JSON object"}
	var second := parse(repair(trimmed))
	if second.ok and second.value is Dictionary:
		return second
	return {"ok": false, "value": null, "error": first.error}


static func repair(text: String) -> String:
	var start := text.find("{")
	if start < 0:
		return text
	var out := PackedStringArray()
	var in_string := false
	var escaped := false
	var depth := 0
	var i := start
	while i < text.length():
		var c := text[i]
		if in_string:
			if escaped:
				escaped = false
				# \' and similar are not legal JSON escapes.
				if c in ["\"", "\\", "/", "b", "f", "n", "r", "t", "u"]:
					out.append("\\" + c)
				elif c == "'":
					out.append(c)
				else:
					out.append("\\\\" + c)
			elif c == "\\":
				escaped = true
			elif c == "\"":
				in_string = false
				out.append(c)
			elif c == "\n":
				out.append("\\n")
			elif c == "\r":
				out.append("\\r")
			elif c == "\t":
				out.append("\\t")
			else:
				out.append(c)
		else:
			if c == "\"":
				in_string = true
				out.append(c)
			elif c == ",":
				var j := i + 1
				while j < text.length() and text[j] in [" ", "\n", "\r", "\t"]:
					j += 1
				if j < text.length() and text[j] in ["}", "]"]:
					pass # Trailing comma.
				else:
					out.append(c)
			elif c in ["T", "F", "N"]:
				var replaced := false
				for pair in [["True", "true"], ["False", "false"], ["None", "null"]]:
					if text.substr(i, pair[0].length()) == pair[0]:
						out.append(pair[1])
						i += pair[0].length() - 1
						replaced = true
						break
				if not replaced:
					out.append(c)
			else:
				out.append(c)
				if c == "{" or c == "[":
					depth += 1
				elif c == "}" or c == "]":
					depth -= 1
					if depth == 0:
						break
		i += 1
	return "".join(out)
