@tool
extends RefCounted
## Separates streamed model text into visible text, reasoning (`<think>`) and textual
## tool calls (`<tool_call>`), which many local models write inline.

const JsonUtil := preload("../core/json_util.gd")

const THINK_TAGS := [["<think>", "</think>"], ["<thinking>", "</thinking>"]]
const CALL_OPEN := "<tool_call>"
const CALL_CLOSE := "</tool_call>"

var text := ""
var reasoning := ""
## Raw bodies of `<tool_call>` blocks, in order.
var call_bodies := PackedStringArray()

var _pending := ""
var _mode := "text"
var _close_tag := ""


## Consumes a chunk and returns {text, reasoning}: what is safe to show right now.
func feed(chunk: String) -> Dictionary:
	_pending += chunk
	return _drain(false)


func finish() -> Dictionary:
	var out := _drain(true)
	# Templates that pre-fill "<think>" make the model emit only the closing tag.
	for tags in THINK_TAGS:
		var at := text.find(tags[1])
		if at >= 0 and reasoning.is_empty() and not text.left(at).contains(tags[0]):
			reasoning = text.substr(0, at).strip_edges()
			text = text.substr(at + tags[1].length())
	text = text.strip_edges()
	reasoning = reasoning.strip_edges()
	return out


func _drain(final: bool) -> Dictionary:
	var out := {"text": "", "reasoning": ""}
	while not _pending.is_empty():
		if _mode == "text":
			var opens := [CALL_OPEN]
			# Reasoning only counts at the start, so prose that mentions the tag survives.
			if text.strip_edges().is_empty() and call_bodies.is_empty():
				for tags in THINK_TAGS:
					opens.append(tags[0])
			var best := -1
			var best_tag := ""
			for tag in opens:
				var at := _pending.find(tag)
				if at >= 0 and (best < 0 or at < best):
					best = at
					best_tag = tag
			if best >= 0 and best_tag != CALL_OPEN and not _pending.substr(0, best).strip_edges().is_empty():
				_emit_text(_pending.substr(0, best + best_tag.length()), out)
				_pending = _pending.substr(best + best_tag.length())
				continue
			if best >= 0:
				_emit_text(_pending.substr(0, best), out)
				_pending = _pending.substr(best + best_tag.length())
				_mode = "call" if best_tag == CALL_OPEN else "think"
				_close_tag = CALL_CLOSE if best_tag == CALL_OPEN else best_tag.replace("<", "</")
				continue
			var keep := 0 if final else _partial_suffix(_pending, opens)
			_emit_text(_pending.substr(0, _pending.length() - keep), out)
			_pending = _pending.substr(_pending.length() - keep)
			break
		var end := _pending.find(_close_tag)
		if _mode == "think":
			if end >= 0:
				_emit_reasoning(_pending.substr(0, end), out)
				_pending = _pending.substr(end + _close_tag.length())
				_mode = "text"
				continue
			var keep_think := 0 if final else _partial_suffix(_pending, [_close_tag])
			_emit_reasoning(_pending.substr(0, _pending.length() - keep_think), out)
			_pending = _pending.substr(_pending.length() - keep_think)
			break
		# Tool call body: held back until complete.
		if end >= 0:
			call_bodies.append(_pending.substr(0, end))
			_pending = _pending.substr(end + _close_tag.length())
			_mode = "text"
			continue
		if final:
			# Models often stop right after the JSON without closing the tag.
			call_bodies.append(_pending)
			_pending = ""
		break
	return out


func _emit_text(value: String, out: Dictionary) -> void:
	text += value
	out.text += value


func _emit_reasoning(value: String, out: Dictionary) -> void:
	reasoning += value
	out.reasoning += value


static func _partial_suffix(value: String, tags: Array) -> int:
	var longest := 0
	for tag: String in tags:
		for size in range(mini(tag.length() - 1, value.length()), longest, -1):
			if value.ends_with(tag.substr(0, size)):
				longest = size
				break
	return longest


## Converts the body of a `<tool_call>` block to {name, raw} or an empty Dictionary.
## Accepts `{"name": ..., "arguments": {...}}` and the `<function=...>` XML dialect.
static func parse_call_body(body: String) -> Dictionary:
	var trimmed := body.strip_edges()
	if trimmed.contains("<function="):
		var fn := RegEx.create_from_string("<function=([^>\\s]+)>").search(trimmed)
		if fn == null:
			return {}
		var args := {}
		var params := RegEx.create_from_string("(?s)<parameter=([^>\\s]+)>\\n?(.*?)\\n?</parameter>")
		for m in params.search_all(trimmed):
			var value: Variant = m.get_string(2)
			var parsed := JsonUtil.parse(value)
			# Strings stay as they were written; the schema decides later.
			args[m.get_string(1)] = parsed.value if parsed.ok and not parsed.value is String else value
		return {"name": fn.get_string(1), "raw": JsonUtil.stringify(args)}
	var parsed_body := JsonUtil.parse_object_lenient(trimmed)
	if not parsed_body.ok or not parsed_body.value.has("name"):
		return {}
	var call_args: Variant = parsed_body.value.get("arguments", parsed_body.value.get("parameters", {}))
	return {
		"name": str(parsed_body.value.name),
		"raw": call_args if call_args is String else JsonUtil.stringify(call_args),
	}
