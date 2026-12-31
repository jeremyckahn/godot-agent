@tool
extends "provider.gd"
## Anthropic Messages API.

const API_VERSION := "2026-10-21"

var _blocks := {}
var _json_parts := {}


func build_request(system: String, messages: Array, tools: Array) -> Dictionary:
	var body := {
		"model": profile.get("model", ""),
		"max_tokens": maxi(int(profile.get("max_output_tokens", 0)), 1) if int(profile.get("max_output_tokens", 0)) > 0 else 32000,
		"messages": _convert(messages),
	}
	if system != "":
		body["system"] = [{"type": "text", "text": system, "cache_control": {"type": "ephemeral"}}]
	if profile.get("stream", true):
		body["stream"] = true
	# Sampling parameters are not part of the current API version, so the profile's
	# temperature is intentionally not sent.
	if str(profile.get("reasoning_effort", "")) != "":
		body["thinking"] = {"type": "adaptive", "display": "summarized"}
		# Current models cannot turn thinking off.
		body["output_config"] = {"effort": "low" if profile.reasoning_effort == "off" else profile.reasoning_effort}
	if not tools.is_empty():
		body["tools"] = tools.map(func(t): return {
			"name": t.name, "description": t.description, "input_schema": t.parameters,
		})
	return {"url": base_url() + "/messages", "headers": _headers(), "body": apply_extra_body(body)}


func build_models_request() -> Dictionary:
	return {"url": base_url() + "/models?limit=1000", "headers": _headers()}


func parse_models(data: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	if data is Dictionary and data.get("data") is Array:
		for item in data.data:
			out.append(str(item.get("id", "")))
	return out


func _headers() -> PackedStringArray:
	var headers := {"anthropic-version": API_VERSION}
	if api_key() != "":
		headers["x-api-key"] = api_key()
	return headers_with(headers)


func _convert(messages: Array) -> Array:
	var out := []
	for message: Dictionary in messages:
		var role := "assistant" if message.role == "assistant" else "user"
		var blocks := []
		match message.role:
			"user":
				for image in message.get("images", []):
					blocks.append(_image_block(image))
				if str(message.content).strip_edges() != "":
					blocks.append({"type": "text", "text": message.content})
			"tool":
				var content: Variant = message.content
				if not message.get("images", []).is_empty():
					content = [{"type": "text", "text": message.content}]
					for image in message.images:
						content.append(_image_block(image))
				var result := {"type": "tool_result", "tool_use_id": message.tool_call_id, "content": content}
				if message.get("is_error", false):
					result["is_error"] = true
				blocks.append(result)
			"assistant":
				var raw: Array = message.get("wire", {}).get("anthropic", [])
				if not raw.is_empty():
					blocks = raw.duplicate(true)
				else:
					if str(message.get("content", "")).strip_edges() != "":
						blocks.append({"type": "text", "text": message.content})
					for call in message.get("tool_calls", []):
						var args := JsonUtil.parse_object_lenient(call.raw)
						blocks.append({"type": "tool_use", "id": call.id, "name": call.name, "input": args.value if args.ok else {}})
		if blocks.is_empty():
			continue
		if not out.is_empty() and out[-1].role == role:
			out[-1].content.append_array(blocks)
		else:
			out.append({"role": role, "content": blocks})
	# Moving cache breakpoint: everything up to the newest user turn is reusable.
	if not out.is_empty() and out[-1].role == "user":
		out[-1].content[-1]["cache_control"] = {"type": "ephemeral"}
	return out


static func _image_block(image: Dictionary) -> Dictionary:
	return {"type": "image", "source": {"type": "base64", "media_type": image.mime, "data": image.data}}


func handle_event(data: Dictionary) -> Dictionary:
	match str(data.get("type", "")):
		"error":
			error = describe_error(JSON.stringify(data))
		"message_start":
			_read_usage(data.get("message", {}).get("usage", {}))
		"content_block_start":
			var index := int(data.index)
			_blocks[index] = data.content_block.duplicate(true)
			_json_parts[index] = ""
			if data.content_block.get("type") == "tool_use":
				var call := {"index": index, "id": data.content_block.id, "name": data.content_block.name, "raw": ""}
				tool_calls.append(call)
				return {"tool": call}
			# Usually empty, but compatible servers may put the first text here.
			return _apply_text(data.content_block)
		"content_block_delta":
			return _apply_delta(int(data.index), data.delta)
		"content_block_stop":
			_close_block(int(data.index))
		"message_delta":
			if data.get("delta", {}).get("stop_reason") != null:
				finish_reason = str(data.delta.stop_reason)
				if finish_reason == "refusal":
					error = _refusal_text(data.delta)
			_read_usage(data.get("usage", {}))
	return {}


func handle_full(data: Dictionary) -> void:
	if data.get("type") == "error":
		handle_event(data)
		return
	var index := 0
	for block in data.get("content", []):
		_blocks[index] = block
		if block.get("type") == "tool_use":
			tool_calls.append({"index": index, "id": block.id, "name": block.name, "raw": JsonUtil.stringify(block.get("input", {}))})
		else:
			_apply_text(block)
		index += 1
	finish_reason = str(data.get("stop_reason", ""))
	if finish_reason == "refusal":
		error = _refusal_text(data)
	_read_usage(data.get("usage", {}))
	_store_wire()


func _apply_text(block: Dictionary) -> Dictionary:
	if block.get("type") == "text" and str(block.get("text", "")) != "":
		text += block.text
		return {"text": block.text}
	if block.get("type") == "thinking" and str(block.get("thinking", "")) != "":
		reasoning += block.thinking
		return {"reasoning": block.thinking}
	return {}


func _apply_delta(index: int, delta: Dictionary) -> Dictionary:
	var block: Dictionary = _blocks.get_or_add(index, {})
	match str(delta.get("type", "")):
		"text_delta":
			block["text"] = str(block.get("text", "")) + delta.text
			text += delta.text
			return {"text": delta.text}
		"thinking_delta":
			block["thinking"] = str(block.get("thinking", "")) + delta.thinking
			reasoning += delta.thinking
			return {"reasoning": delta.thinking}
		"signature_delta":
			block["signature"] = str(block.get("signature", "")) + delta.signature
		"input_json_delta":
			_json_parts[index] = str(_json_parts.get(index, "")) + delta.partial_json
			for call in tool_calls:
				if call.index == index:
					call.raw += delta.partial_json
					return {"tool": call}
	return {}


func _close_block(index: int) -> void:
	var block: Dictionary = _blocks.get(index, {})
	if block.get("type") == "tool_use":
		for call in tool_calls:
			if call.index == index and call.raw == "":
				call.raw = JsonUtil.stringify(block.get("input", {}))
			if call.index == index:
				var args := JsonUtil.parse_object_lenient(call.raw)
				block["input"] = args.value if args.ok else {}
	_store_wire()


func _store_wire() -> void:
	var ordered := []
	var keys := _blocks.keys()
	keys.sort()
	for key in keys:
		var block: Dictionary = _blocks[key]
		if block.get("type") == "text" and str(block.get("text", "")).strip_edges() == "":
			continue # The API rejects empty text blocks.
		ordered.append(block)
	wire["anthropic"] = ordered


static func _refusal_text(source: Dictionary) -> String:
	var details: Variant = source.get("stop_details")
	var explanation := str(details.explanation) if details is Dictionary and details.get("explanation") != null else ""
	return ("The model declined this request. " + explanation).strip_edges()


func _read_usage(u: Variant) -> void:
	if not u is Dictionary:
		return
	if u.get("input_tokens") != null:
		usage.cached = int(u.get("cache_read_input_tokens") if u.get("cache_read_input_tokens") != null else 0)
		var created := int(u.get("cache_creation_input_tokens") if u.get("cache_creation_input_tokens") != null else 0)
		usage.input = int(u.input_tokens) + usage.cached + created
	if u.get("output_tokens") != null:
		usage.output = int(u.output_tokens)


## Drops thinking blocks from a history. Used once when the API reports that they no
## longer match the conversation (for example after switching model or toolset).
static func strip_thinking(messages: Array) -> bool:
	var changed := false
	for message: Dictionary in messages:
		var raw: Array = message.get("wire", {}).get("anthropic", [])
		var kept := raw.filter(func(b): return not b.get("type") in ["thinking", "redacted_thinking"])
		if kept.size() != raw.size():
			message.wire["anthropic"] = kept
			changed = true
	return changed
