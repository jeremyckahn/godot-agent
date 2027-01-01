@tool
extends "provider.gd"
## Ollama's native API. Preferred over its /v1 endpoint because it accepts `num_ctx`;
## without it Ollama silently truncates long agent prompts to its default context.


func uses_ndjson() -> bool:
	return true


func build_request(system: String, messages: Array, tools: Array) -> Dictionary:
	var options := {"num_ctx": int(profile.get("context_window", 32768))}
	if int(profile.get("max_output_tokens", 0)) > 0:
		options["num_predict"] = int(profile.max_output_tokens)
	if profile.get("temperature") != null:
		options["temperature"] = profile.temperature
	var body := {
		"model": profile.get("model", ""),
		"messages": _convert(system, messages),
		"stream": profile.get("stream", true),
		"options": options,
	}
	var effort := str(profile.get("reasoning_effort", ""))
	if effort == "off":
		body["think"] = false
	elif effort != "":
		# Only some models accept levels; `true` works for every thinking model.
		body["think"] = effort if str(profile.get("model", "")).contains("gpt-oss") else true
	if not tools.is_empty():
		body["tools"] = tools.map(func(t): return {
			"type": "function",
			"function": {"name": t.name, "description": t.description, "parameters": t.parameters},
		})
	return {"url": _root() + "/api/chat", "headers": _headers(), "body": apply_extra_body(body)}


func build_models_request() -> Dictionary:
	return {"url": _root() + "/api/tags", "headers": _headers()}


func parse_models(data: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	if data is Dictionary and data.get("models") is Array:
		for item in data.models:
			out.append(str(item.get("name", item.get("model", ""))))
	return out


## Accepts the URL with or without the /v1 or /api suffix people tend to paste.
func _root() -> String:
	return base_url().trim_suffix("/v1").trim_suffix("/api")


func _headers() -> PackedStringArray:
	return headers_with({"Authorization": "Bearer " + api_key()} if api_key() != "" else {})


func _convert(system: String, messages: Array) -> Array:
	var out := []
	if system != "":
		out.append({"role": "system", "content": system})
	for message: Dictionary in merge_user_messages(messages):
		var entry := {"role": message.role, "content": message.get("content", "")}
		if not message.get("images", []).is_empty():
			entry["images"] = message.images.map(func(i): return i.data)
		if message.role == "tool":
			entry["tool_name"] = message.name
		elif message.role == "assistant":
			if str(message.get("reasoning", "")) != "":
				entry["thinking"] = message.reasoning
			if not message.get("tool_calls", []).is_empty():
				entry["tool_calls"] = message.tool_calls.map(func(c):
					var args := JsonUtil.parse_object_lenient(c.raw)
					return {"function": {"name": c.name, "arguments": args.value if args.ok else {}}})
		out.append(entry)
	return out


func handle_event(data: Dictionary) -> Dictionary:
	if data.get("error") != null:
		error = str(data.error)
		return {}
	var out := {}
	var message: Variant = data.get("message")
	if message is Dictionary:
		if message.get("content") is String and message.content != "":
			text += message.content
			out["text"] = message.content
		if message.get("thinking") is String and message.thinking != "":
			reasoning += message.thinking
			out["reasoning"] = message.thinking
		if message.get("tool_calls") is Array:
			for call in message.tool_calls:
				var fn: Dictionary = call.get("function", {})
				var args: Variant = fn.get("arguments", {})
				tool_calls.append({
					"index": tool_calls.size(), "id": new_call_id(), "name": str(fn.get("name", "")),
					"raw": args if args is String else JsonUtil.stringify(args),
				})
				out["tool"] = tool_calls[-1]
	if data.get("done", false):
		finish_reason = str(data.get("done_reason", "stop"))
		usage.input = int(data.get("prompt_eval_count", 0))
		usage.output = int(data.get("eval_count", 0))
	return out


func handle_full(data: Dictionary) -> void:
	handle_event(data)
