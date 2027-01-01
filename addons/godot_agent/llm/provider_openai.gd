@tool
extends "provider.gd"
## OpenAI Chat Completions, as implemented by OpenAI, LM Studio, llama.cpp, vLLM,
## Ollama's /v1 endpoint, OpenRouter, Groq, DeepSeek, Gemini's compatibility API, etc.


func build_request(system: String, messages: Array, tools: Array) -> Dictionary:
	var body := {"model": profile.get("model", ""), "messages": _convert(system, messages)}
	if profile.get("stream", true):
		body["stream"] = true
		body["stream_options"] = {"include_usage": true}
	var max_tokens := int(profile.get("max_output_tokens", 0))
	if max_tokens > 0:
		var official := base_url().contains("api.openai.com") or base_url().contains(".openai.azure.com")
		body["max_completion_tokens" if official else "max_tokens"] = max_tokens
	if profile.get("temperature") != null:
		body["temperature"] = profile.temperature
	var effort := str(profile.get("reasoning_effort", ""))
	if effort == "off":
		if base_url().begins_with("http://") and not base_url().contains(":11434"):
			# llama.cpp, vLLM and similar servers pass this on to the model's chat template.
			body["chat_template_kwargs"] = {"enable_thinking": false}
		else:
			# Hosted services reject unknown fields. Ollama understands this one, too.
			body["reasoning_effort"] = "none"
	elif effort != "":
		body["reasoning_effort"] = effort
	if not tools.is_empty():
		body["tools"] = tools.map(func(t): return {
			"type": "function",
			"function": {"name": t.name, "description": t.description, "parameters": t.parameters},
		})
	return {"url": base_url() + "/chat/completions", "headers": _headers(), "body": apply_extra_body(body)}


func build_models_request() -> Dictionary:
	return {"url": base_url() + "/models", "headers": _headers()}


func parse_models(data: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	var list: Variant = data.get("data", data.get("models", [])) if data is Dictionary else data
	if list is Array:
		for item in list:
			out.append(str(item.get("id", item.get("name", ""))) if item is Dictionary else str(item))
	return out


func _headers() -> PackedStringArray:
	var headers := {}
	if api_key() != "":
		headers["Authorization"] = "Bearer " + api_key()
	return headers_with(headers)


func _convert(system: String, messages: Array) -> Array:
	var out := []
	if system != "":
		out.append({"role": "system", "content": system})
	# The tool role cannot carry images, so they follow as a user message once every
	# result of the batch has been delivered.
	var pending_images := []
	var flat := []
	for message: Dictionary in messages:
		if message.role != "tool" and not pending_images.is_empty():
			flat.append({"role": "user", "content": "Images returned by the tools above:", "images": pending_images})
			pending_images = []
		flat.append(message)
		if message.role == "tool":
			pending_images.append_array(message.get("images", []))
	if not pending_images.is_empty():
		flat.append({"role": "user", "content": "Images returned by the tools above:", "images": pending_images})

	for message: Dictionary in merge_user_messages(flat):
		match message.role:
			"user":
				var images: Array = message.get("images", [])
				if images.is_empty():
					out.append({"role": "user", "content": message.content})
				else:
					var parts := [{"type": "text", "text": message.content}]
					for image in images:
						parts.append({"type": "image_url", "image_url": {"url": "data:%s;base64,%s" % [image.mime, image.data]}})
					out.append({"role": "user", "content": parts})
			"assistant":
				var entry := {"role": "assistant", "content": message.get("content", "")}
				var extra: Dictionary = message.get("wire", {}).get("openai", {})
				if extra.has("reasoning_field"):
					entry[extra.reasoning_field] = message.get("reasoning", "")
				if extra.has("reasoning_details"):
					entry["reasoning_details"] = extra.reasoning_details
				var calls: Array = message.get("tool_calls", [])
				if not calls.is_empty():
					var call_extras: Dictionary = extra.get("call_extras", {})
					entry["tool_calls"] = calls.map(func(c):
						var call := {
							"id": c.id, "type": "function",
							"function": {"name": c.name, "arguments": _valid_arguments(c.raw)},
						}
						call.merge(call_extras.get(c.id, {}))
						return call)
					if entry.content == "":
						entry.content = null
				out.append(entry)
			"tool":
				out.append({"role": "tool", "tool_call_id": message.tool_call_id, "content": message.content})
	return out


## Servers that re-parse the history reject malformed JSON, so never send any back.
static func _valid_arguments(raw: String) -> String:
	if JsonUtil.parse(raw).ok and not JsonUtil.has_control_characters(raw):
		return raw
	var lenient := JsonUtil.parse_object_lenient(raw)
	return JsonUtil.stringify(lenient.value) if lenient.ok else "{}"


func handle_event(data: Dictionary) -> Dictionary:
	if data.get("error") != null:
		error = describe_error(JSON.stringify(data))
		return {}
	_read_usage(data)
	var choices: Variant = data.get("choices")
	if not choices is Array or choices.is_empty():
		return {}
	var choice: Dictionary = choices[0]
	if choice.get("finish_reason") != null:
		finish_reason = str(choice.finish_reason)
	var delta: Variant = choice.get("delta", choice.get("message"))
	return _apply(delta) if delta is Dictionary else {}


func handle_full(data: Dictionary) -> void:
	handle_event(data)


func _apply(delta: Dictionary) -> Dictionary:
	var out := {}
	var content: Variant = delta.get("content")
	if content is Array: # Some servers return content parts.
		content = "".join(content.map(func(p): return str(p.get("text", "")) if p is Dictionary else str(p)))
	if content is String and content != "":
		text += content
		out["text"] = content
	for field in ["reasoning_content", "reasoning"]:
		if delta.get(field) is String and delta[field] != "":
			reasoning += delta[field]
			out["reasoning"] = delta[field]
			_wire()["reasoning_field"] = field
			break
	if delta.get("reasoning_details") is Array:
		_wire().get_or_add("reasoning_details", []).append_array(delta.reasoning_details)
	if delta.get("refusal") is String:
		text += delta.refusal
		out["text"] = out.get("text", "") + delta.refusal
	var calls: Variant = delta.get("tool_calls")
	if calls is Array:
		for call in calls:
			if call is Dictionary:
				_apply_call(call)
				out["tool"] = tool_calls[-1]
	return out


func _apply_call(call: Dictionary) -> void:
	var id := str(call.id) if call.get("id") != null else ""
	var index := int(call.index) if call.get("index") != null else -1
	var fn: Variant = call.get("function")
	var starts_call: bool = fn is Dictionary and fn.get("name") is String and fn.name != ""
	var target: Dictionary = {}
	for existing in tool_calls:
		# Some servers reuse index 0 for every parallel call; a new id together with a
		# name marks a new call. Others vary the id per fragment, which does not.
		if index >= 0 and existing.index == index and (id == "" or existing.id == id or not starts_call):
			target = existing
	if target.is_empty() and index < 0 and id == "" and not tool_calls.is_empty() and not starts_call:
		target = tool_calls[-1]
	if target.is_empty():
		target = {"index": index, "id": id if id != "" else new_call_id(), "name": "", "raw": ""}
		tool_calls.append(target)
	if fn is Dictionary:
		if starts_call and target.name == "":
			target.name = fn.name
		var args: Variant = fn.get("arguments")
		if args is String:
			target.raw += args
		elif args is Dictionary:
			target.raw = JsonUtil.stringify(args)
	# e.g. Gemini's thought signatures, which must be returned untouched.
	if call.get("extra_content") != null:
		_wire().get_or_add("call_extras", {})[target.id] = {"extra_content": call.extra_content}


func _wire() -> Dictionary:
	return wire.get_or_add("openai", {})


func _read_usage(data: Dictionary) -> void:
	var u: Variant = data.get("usage")
	if u is Dictionary:
		usage.input = int(u.get("prompt_tokens") if u.get("prompt_tokens") != null else usage.input)
		usage.output = int(u.get("completion_tokens") if u.get("completion_tokens") != null else usage.output)
		var details: Variant = u.get("prompt_tokens_details")
		if details is Dictionary and details.get("cached_tokens") != null:
			usage.cached = int(details.cached_tokens)
