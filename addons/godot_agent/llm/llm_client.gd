@tool
extends RefCounted
## Provider-neutral chat client: picks the wire format, streams, retries transient
## failures and normalizes the response.

signal text_delta(text: String)
signal reasoning_delta(text: String)
signal tool_delta(name: String, received_chars: int)
signal retrying(attempt: int, delay: float, reason: String)

const HttpStream := preload("http_stream.gd")
const SseParser := preload("sse_parser.gd")
const LineBuffer := preload("line_buffer.gd")
const TextParser := preload("text_parser.gd")
const JsonUtil := preload("../core/json_util.gd")
const Provider := preload("provider.gd")
const ProviderOpenAI := preload("provider_openai.gd")
const ProviderAnthropic := preload("provider_anthropic.gd")
const ProviderOllama := preload("provider_ollama.gd")

const RETRY_STATUS := [408, 409, 425, 429, 500, 502, 503, 504, 520, 522, 524, 529]

## Delay before the first retry; doubles on each attempt.
var retry_base_delay := 2.0
## Where to keep the last request that the server refused; empty keeps none.
var diagnostics_path := ""
var _http: HttpStream
var _cancelled := false


static func create_provider(profile: Dictionary) -> Provider:
	match str(profile.get("api", "openai")):
		"anthropic":
			return ProviderAnthropic.new(profile)
		"ollama":
			return ProviderOllama.new(profile)
	return ProviderOpenAI.new(profile)


func cancel() -> void:
	_cancelled = true
	if _http:
		_http.cancel()


## Sends one chat request. Returns {ok, error, error_kind, status, message, finish_reason, usage}
## where message is a neutral assistant message.
func chat(profile: Dictionary, system: String, messages: Array, tools: Array) -> Dictionary:
	_cancelled = false
	var stripped_thinking := false
	var attempt := 0
	while true:
		var result := await _attempt(profile, system, messages, tools)
		if result.ok or _cancelled:
			return result
		if result.status == 400 and not stripped_thinking and str(result.error).to_lower().contains("thinking") \
				and ProviderAnthropic.strip_thinking(messages):
			stripped_thinking = true
			continue
		var transient: bool = result.status in RETRY_STATUS or result.error_kind in ["dropped", "connect"]
		# Once output was shown, a silent restart would duplicate it.
		if not transient or result.started or attempt >= int(profile.get("max_retries", 3)):
			return result
		# A refused local connection means the server is off; waiting will not start it.
		if result.error_kind == "connect" and attempt >= 1:
			return result
		attempt += 1
		var delay := maxf(retry_base_delay * pow(2.0, attempt - 1), float(result.retry_after))
		retrying.emit(attempt, delay, result.error)
		var until := Time.get_ticks_msec() + int(minf(delay, 120.0) * 1000.0)
		while Time.get_ticks_msec() < until and not _cancelled:
			await (Engine.get_main_loop() as SceneTree).process_frame
		if _cancelled:
			result.error_kind = "cancelled"
			result.error = "Cancelled."
			return result
	return {}


func _attempt(profile: Dictionary, system: String, messages: Array, tools: Array) -> Dictionary:
	var result := {
		"ok": false, "error": "", "error_kind": "", "status": 0, "started": false, "retry_after": 0.0,
		"message": {}, "finish_reason": "", "usage": {}, "incomplete": false, "details_file": "",
	}
	var provider := create_provider(profile)
	var textual_tools: bool = profile.get("tool_mode", "native") == "text" and not tools.is_empty()
	var request: Dictionary
	if textual_tools:
		request = provider.build_request(system + "\n\n" + textual_tool_prompt(tools), to_textual_history(messages), [])
	else:
		request = provider.build_request(system, messages, tools)

	var parser := TextParser.new()
	var raw_body := PackedByteArray()
	var framing: RefCounted = LineBuffer.new() if provider.uses_ndjson() else SseParser.new()
	var streaming: bool = request.body.get("stream", false)
	var ended := [false]
	var consume := func(payloads: PackedStringArray) -> void:
		for payload in payloads:
			if payload.strip_edges() == "[DONE]":
				ended[0] = true
				continue
			if payload.strip_edges().is_empty():
				continue
			var parsed := JsonUtil.parse(payload)
			if not parsed.ok or not parsed.value is Dictionary:
				continue
			var delta: Dictionary = provider.handle_event(parsed.value)
			if delta.has("reasoning"):
				result.started = true
				reasoning_delta.emit(delta.reasoning)
			if delta.has("text"):
				result.started = true
				var visible := parser.feed(delta.text)
				if visible.reasoning != "":
					reasoning_delta.emit(visible.reasoning)
				if visible.text != "":
					text_delta.emit(visible.text)
			if delta.has("tool"):
				result.started = true
				tool_delta.emit(delta.tool.name, delta.tool.raw.length())
	var on_chunk := func(chunk: PackedByteArray) -> int:
		# Kept only until the format is known, for servers that ignore `stream`.
		if not streaming or not result.started:
			raw_body.append_array(chunk)
		if streaming:
			consume.call(framing.feed(chunk))
		if ended[0]:
			return HttpStream.Body.DONE
		# Usage numbers may still follow the finish reason.
		return HttpStream.Body.ENDING if streaming and provider.finish_reason != "" else HttpStream.Body.MORE

	_http = HttpStream.new()
	var http := await _http.request(HTTPClient.METHOD_POST, request.url, request.headers,
			JsonUtil.stringify(request.body), on_chunk, {
				"idle_timeout": profile.get("timeout", 600.0),
				"insecure_tls": profile.get("insecure_tls", false),
			})
	_http = null
	result.status = http.status
	if not http.ok:
		result.error_kind = http.error_kind
		result.error = http.error
		if http.error_kind == "http":
			result.error = "HTTP %d: %s" % [http.status, Provider.describe_error(http.body)]
			result.retry_after = float(str(http.headers.get("retry-after", "0")))
			result.details_file = _save_diagnostics(profile, request, http)
		return result
	if streaming:
		consume.call(framing.flush())
	if not result.started and provider.error == "" and provider.finish_reason == "":
		var full := JsonUtil.parse(raw_body.get_string_from_utf8())
		if full.ok and full.value is Dictionary:
			provider.handle_full(full.value)
			parser.feed(provider.text)
		elif raw_body.size() > 0:
			result.error = "Unexpected response. Check that the base URL points at an API endpoint: " \
					+ raw_body.get_string_from_utf8().strip_edges().left(200)
			result.error_kind = "protocol"
			return result
	if provider.error != "":
		result.error = provider.error
		result.error_kind = "refusal" if provider.finish_reason == "refusal" else "api"
		return result

	var tail := parser.finish()
	if tail.text != "":
		text_delta.emit(tail.text)
	var calls := []
	for call in provider.tool_calls:
		calls.append({"id": call.id, "name": call.name, "raw": call.raw if call.raw != "" else "{}"})
	if calls.is_empty() and not tools.is_empty():
		calls = _textual_calls(parser, tools)
	if provider.text.is_empty() and provider.reasoning.is_empty() and calls.is_empty() and provider.finish_reason == "":
		result.error = "The server returned an empty response."
		result.error_kind = "dropped"
		return result
	var message := {"role": "assistant", "content": parser.text}
	var all_reasoning := (provider.reasoning + "\n" + parser.reasoning).strip_edges()
	if all_reasoning != "":
		message["reasoning"] = all_reasoning
	if not calls.is_empty():
		message["tool_calls"] = calls
	if not provider.wire.is_empty():
		message["wire"] = provider.wire
	result.message = message
	result.finish_reason = "length" if provider.finish_reason in ["length", "max_tokens", "model_context_window_exceeded"] else provider.finish_reason
	result.usage = provider.usage
	result.incomplete = streaming and result.started and not ended[0] and provider.finish_reason == ""
	result.ok = true
	return result


## Writes down a refused request exactly as it was sent, without headers and API key.
func _save_diagnostics(profile: Dictionary, request: Dictionary, http: Dictionary) -> String:
	# These are about the account, not about the request.
	if diagnostics_path == "" or http.status in [401, 402, 403, 429]:
		return ""
	DirAccess.make_dir_recursive_absolute(diagnostics_path.get_base_dir())
	var file := FileAccess.open(diagnostics_path, FileAccess.WRITE)
	if file == null:
		return ""
	var version := Engine.get_version_info()
	var text := "Time: %s\nGodot: %s, %s\nAPI type: %s\nURL: %s\nStatus: %d\n\n--- Response ---\n%s\n\n--- Request ---\n%s\n" % [
		Time.get_datetime_string_from_system(true), version.string, OS.get_name(), profile.get("api", ""),
		str(request.url).get_slice("?", 0), http.status, http.body, JsonUtil.stringify(request.body)]
	var key: String = create_provider(profile).api_key()
	if key != "":
		text = text.replace(key, "(API key)")
	file.store_string(text)
	file.close()
	return diagnostics_path


## Interprets inline `<tool_call>` text. Unknown names are put back as plain text so an
## answer that merely talks about the syntax is not lost.
static func _textual_calls(parser: TextParser, tools: Array) -> Array:
	var known := tools.map(func(t): return t.name)
	var calls := []
	for body in parser.call_bodies:
		var call := TextParser.parse_call_body(body)
		if not call.is_empty() and call.name in known:
			calls.append({"id": Provider.new_call_id(), "name": call.name, "raw": call.raw})
		elif body.strip_edges().begins_with("{"):
			# Clearly meant as a call: let the agent report what is wrong with it.
			calls.append({"id": Provider.new_call_id(), "name": call.get("name", "invalid_tool_call"), "raw": call.get("raw", body)})
		else:
			parser.text += "\n%s%s%s" % [TextParser.CALL_OPEN, body, TextParser.CALL_CLOSE]
	return calls


static func textual_tool_prompt(tools: Array) -> String:
	var lines := PackedStringArray([
		"# Calling tools",
		"To call a tool, write a block in exactly this format, with valid JSON inside:",
		"<tool_call>",
		"{\"name\": \"tool_name\", \"arguments\": {\"argument\": \"value\"}}",
		"</tool_call>",
		"You may write several blocks. Stop after the last block and wait: results arrive in <tool_result> blocks. Never write <tool_result> yourself.",
		"",
		"Available tools, as JSON Schema:",
	])
	for tool in tools:
		lines.append(JsonUtil.stringify({"name": tool.name, "description": tool.description, "parameters": tool.parameters}))
	return "\n".join(lines)


static func to_textual_history(messages: Array) -> Array:
	var out := []
	for message: Dictionary in messages:
		match message.role:
			"assistant":
				var content := str(message.get("content", ""))
				for call in message.get("tool_calls", []):
					var args := JsonUtil.parse_object_lenient(call.raw)
					content += "\n<tool_call>\n%s\n</tool_call>" % JsonUtil.stringify({"name": call.name, "arguments": args.value if args.ok else {}})
				out.append({"role": "assistant", "content": content.strip_edges()})
			"tool":
				out.append({
					"role": "user",
					"content": "<tool_result name=\"%s\">\n%s\n</tool_result>" % [message.name, message.content],
					"images": message.get("images", []),
				})
			_:
				out.append(message)
	return out


## Lists models available at the endpoint. Returns {ok, models, error}.
func list_models(profile: Dictionary) -> Dictionary:
	var provider := create_provider(profile)
	var request := provider.build_models_request()
	_http = HttpStream.new()
	var http := await _http.request(HTTPClient.METHOD_GET, request.url, request.headers, "", Callable(),
			{"idle_timeout": 30.0, "connect_timeout": 10.0, "insecure_tls": profile.get("insecure_tls", false)})
	_http = null
	if not http.ok:
		var detail: String = http.error
		if http.error_kind == "http":
			detail += ": " + Provider.describe_error(http.body)
		return {"ok": false, "models": PackedStringArray(), "error": detail}
	var parsed := JsonUtil.parse(http.body)
	if not parsed.ok:
		return {"ok": false, "models": PackedStringArray(), "error": "The server did not return JSON."}
	var models := provider.parse_models(parsed.value)
	models.sort()
	return {"ok": true, "models": models, "error": ""}
