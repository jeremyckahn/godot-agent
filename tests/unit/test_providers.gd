extends "../support/test_case.gd"

const OpenAI := preload("res://addons/godot_agent/llm/provider_openai.gd")
const Anthropic := preload("res://addons/godot_agent/llm/provider_anthropic.gd")
const Ollama := preload("res://addons/godot_agent/llm/provider_ollama.gd")
const Provider := preload("res://addons/godot_agent/llm/provider.gd")

const TOOLS := [{"name": "t", "description": "d", "parameters": {"type": "object", "properties": {}}}]
const HISTORY := [
	{"role": "user", "content": "hi"},
	{"role": "assistant", "content": "", "tool_calls": [{"id": "c1", "name": "t", "raw": "{\"a\": 1}"}, {"id": "c2", "name": "t", "raw": "{broken"}]},
	{"role": "tool", "tool_call_id": "c1", "name": "t", "content": "r1", "images": [{"mime": "image/png", "data": "QUJD"}]},
	{"role": "tool", "tool_call_id": "c2", "name": "t", "content": "bad", "is_error": true},
	{"role": "user", "content": "next"},
]


func _profile(extra := {}) -> Dictionary:
	var out := {"base_url": "http://h/v1/", "model": "m", "api_key": "k", "max_output_tokens": 0, "stream": true, "temperature": null,
		"reasoning_effort": "", "context_window": 8192, "extra_headers": {}, "extra_body": {}}
	out.merge(extra, true)
	return out


func test_openai_request() -> void:
	var request := OpenAI.new(_profile({"max_output_tokens": 50, "temperature": 0.5})).build_request("sys", HISTORY, TOOLS)
	eq(request.url, "http://h/v1/chat/completions")
	ok("Authorization: Bearer k" in request.headers)
	var body: Dictionary = request.body
	eq([body.stream, body.max_tokens, body.temperature], [true, 50, 0.5])
	eq(body.tools[0], {"type": "function", "function": TOOLS[0]})
	var roles: Array = body.messages.map(func(m): return m.role)
	eq(roles, ["system", "user", "assistant", "tool", "tool", "user"])
	eq(body.messages[2].tool_calls[0].function.arguments, "{\"a\": 1}")
	eq(body.messages[2].tool_calls[1].function.arguments, "{}", "malformed arguments are never sent back")
	eq(body.messages[2].content, null)
	# The tool image is delivered with the following user message.
	eq(body.messages[5].content[1].image_url.url, "data:image/png;base64,QUJD")
	contains(body.messages[5].content[0].text, "next")


func test_openai_official_uses_max_completion_tokens() -> void:
	var body: Dictionary = OpenAI.new(_profile({"base_url": "https://api.openai.com/v1", "max_output_tokens": 5})).build_request("", [], []).body
	ok(body.has("max_completion_tokens") and not body.has("max_tokens"))
	ok(not body.has("temperature") and not body.has("tools"))


func test_extra_body_and_headers() -> void:
	var request := OpenAI.new(_profile({"extra_body": {"stream_options": null, "options": {"x": 1}}, "extra_headers": {"authorization": "Token z", "X-A": "b\r\nEvil: 1"}})).build_request("", [], [])
	ok(not request.body.has("stream_options"))
	eq(request.body.options, {"x": 1})
	ok("authorization: Token z" in request.headers)
	ok(not "Authorization: Bearer k" in request.headers)
	ok("X-A: bEvil: 1" in request.headers, "header injection is neutralized")


func test_env_api_key() -> void:
	OS.set_environment("AGENT_TEST_KEY", "secret")
	eq(OpenAI.new(_profile({"api_key": "env:AGENT_TEST_KEY"})).api_key(), "secret")


func test_openai_stream_with_parallel_calls_and_reasoning() -> void:
	var p := OpenAI.new(_profile())
	p.handle_event({"choices": [{"delta": {"reasoning_content": "hm"}}]})
	eq(p.handle_event({"choices": [{"delta": {"content": "Hi"}}]}), {"text": "Hi"})
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "a", "function": {"name": "x", "arguments": "{\"p\""}}]}}]})
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": ":1}"}}]}}]})
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 1, "id": "b", "function": {"name": "y", "arguments": "{}"}}]}, "finish_reason": "tool_calls"}]})
	p.handle_event({"choices": [], "usage": {"prompt_tokens": 9, "completion_tokens": 3, "prompt_tokens_details": {"cached_tokens": 4}}})
	eq(p.tool_calls.map(func(c): return [c.id, c.name, c.raw]), [["a", "x", "{\"p\":1}"], ["b", "y", "{}"]])
	eq([p.text, p.reasoning, p.finish_reason], ["Hi", "hm", "tool_calls"])
	eq(p.usage, {"input": 9, "output": 3, "cached": 4})
	# Reasoning is echoed under the name the server used.
	var echoed: Dictionary = OpenAI.new(_profile()).build_request("", [{"role": "assistant", "content": "Hi", "reasoning": "hm", "wire": p.wire}], []).body.messages[0]
	eq(echoed.reasoning_content, "hm")


func test_openai_server_quirks() -> void:
	# Same index for every parallel call.
	var p := OpenAI.new(_profile())
	for id in ["a", "b"]:
		p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": id, "function": {"name": "x", "arguments": "{}"}}]}}]})
	eq(p.tool_calls.size(), 2)
	# A new id on every fragment of one call.
	p = OpenAI.new(_profile())
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "a", "function": {"name": "x", "arguments": "{"}}]}}]})
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "zz", "function": {"arguments": "}"}}]}}]})
	eq(p.tool_calls.map(func(c): return c.raw), ["{}"])
	# No index, no id, arguments as an object.
	p = OpenAI.new(_profile())
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"function": {"name": "x", "arguments": {"n": 2.0}}}]}}]})
	eq(p.tool_calls[0].raw, "{\"n\":2}")
	ok(p.tool_calls[0].id != "")
	p.handle_event({"error": {"message": "overloaded"}})
	eq(p.error, "overloaded")


func test_openai_preserves_call_extras() -> void:
	var p := OpenAI.new(_profile())
	p.handle_event({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "a", "function": {"name": "x", "arguments": "{}"}, "extra_content": {"google": {"thought_signature": "sig"}}}]}}]})
	var message := {"role": "assistant", "content": "", "tool_calls": p.tool_calls, "wire": p.wire}
	var sent: Dictionary = OpenAI.new(_profile()).build_request("", [message], []).body.messages[0]
	eq(sent.tool_calls[0].extra_content.google.thought_signature, "sig")


func test_reasoning_off() -> void:
	var build := func(provider: GDScript, url: String) -> Dictionary:
		return provider.new(_profile({"reasoning_effort": "off", "base_url": url})).build_request("", [], []).body
	var local: Dictionary = build.call(OpenAI, "http://localhost:8080/v1")
	eq(local.chat_template_kwargs, {"enable_thinking": false})
	ok(not local.has("reasoning_effort"))
	for url in ["https://api.openai.com/v1", "http://localhost:11434/v1"]:
		var body: Dictionary = build.call(OpenAI, url)
		eq(body.reasoning_effort, "none")
		ok(not body.has("chat_template_kwargs"))
	eq(build.call(Ollama, "http://localhost:11434").think, false)
	eq(build.call(Anthropic, "https://h/v1").output_config, {"effort": "low"})


func test_anthropic_request() -> void:
	var request := Anthropic.new(_profile({"temperature": 0.3, "reasoning_effort": "high"})).build_request("sys", HISTORY, TOOLS)
	eq(request.url, "http://h/v1/messages")
	ok("x-api-key: k" in request.headers)
	var body: Dictionary = request.body
	ok(not body.has("temperature"))
	ok(body.max_tokens > 0)
	eq(body.output_config, {"effort": "high"})
	eq(body.system[0].cache_control, {"type": "ephemeral"})
	eq(body.messages.map(func(m): return m.role), ["user", "assistant", "user"])
	var results: Array = body.messages[2].content
	eq(results.map(func(b): return b.type), ["tool_result", "tool_result", "text"], "all results share one user message")
	eq(results[0].content[1].source.media_type, "image/png")
	eq(results[1].is_error, true)
	eq(results[2].cache_control, {"type": "ephemeral"})


func test_anthropic_stream_round_trip() -> void:
	var p := Anthropic.new(_profile())
	for event in [
		{"type": "message_start", "message": {"usage": {"input_tokens": 10, "cache_read_input_tokens": 5, "cache_creation_input_tokens": 1}}},
		{"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": "", "signature": ""}},
		{"type": "content_block_delta", "index": 0, "delta": {"type": "thinking_delta", "thinking": "let me see"}},
		{"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": "S1"}},
		{"type": "content_block_stop", "index": 0},
		{"type": "content_block_start", "index": 1, "content_block": {"type": "text", "text": ""}},
		{"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "Hello"}},
		{"type": "content_block_stop", "index": 1},
		{"type": "content_block_start", "index": 2, "content_block": {"type": "tool_use", "id": "tu", "name": "x", "input": {}}},
		{"type": "content_block_delta", "index": 2, "delta": {"type": "input_json_delta", "partial_json": "{\"a\":"}},
		{"type": "content_block_delta", "index": 2, "delta": {"type": "input_json_delta", "partial_json": " 1}"}},
		{"type": "content_block_stop", "index": 2},
		{"type": "message_delta", "delta": {"stop_reason": "tool_use"}, "usage": {"output_tokens": 7}},
		{"type": "message_stop"},
	]:
		p.handle_event(event)
	eq([p.text, p.reasoning, p.finish_reason], ["Hello", "let me see", "tool_use"])
	eq(p.usage, {"input": 16, "output": 7, "cached": 5})
	eq(p.tool_calls[0].raw, "{\"a\": 1}")
	var message := {"role": "assistant", "content": p.text, "tool_calls": p.tool_calls, "wire": p.wire}
	var blocks: Array = Anthropic.new(_profile()).build_request("", [{"role": "user", "content": "q"}, message], []).body.messages[1].content
	eq(blocks[0], {"type": "thinking", "thinking": "let me see", "signature": "S1"})
	eq(blocks[2].input, {"a": 1.0})
	ok(Anthropic.strip_thinking([message]))
	eq(message.wire.anthropic.size(), 2)
	ok(not Anthropic.strip_thinking([message]))


func test_anthropic_tool_without_arguments_and_refusal() -> void:
	var p := Anthropic.new(_profile())
	p.handle_event({"type": "content_block_start", "index": 0, "content_block": {"type": "tool_use", "id": "tu", "name": "x", "input": {}}})
	p.handle_event({"type": "content_block_stop", "index": 0})
	eq(p.tool_calls[0].raw, "{}")
	p.handle_event({"type": "message_delta", "delta": {"stop_reason": "refusal", "stop_details": {"explanation": "Because."}}})
	contains(p.error, "Because.")


func test_ollama_request_and_stream() -> void:
	var p := Ollama.new(_profile({"base_url": "http://localhost:11434/v1", "max_output_tokens": 9}))
	var request := p.build_request("sys", HISTORY, TOOLS)
	eq(request.url, "http://localhost:11434/api/chat", "the /v1 suffix is tolerated")
	eq(request.body.options, {"num_ctx": 8192, "num_predict": 9})
	eq(request.body.messages[2].tool_calls[0].function.arguments, {"a": 1.0})
	eq(request.body.messages[3].tool_name, "t")
	eq(request.body.messages[3].images, ["QUJD"])
	ok(p.uses_ndjson())
	p.handle_event({"message": {"content": "", "thinking": "hmm"}, "done": false})
	p.handle_event({"message": {"content": "ok", "tool_calls": [{"function": {"name": "x", "arguments": {"n": 1.0}}}]}, "done": false})
	p.handle_event({"message": {"content": ""}, "done": true, "done_reason": "stop", "prompt_eval_count": 3, "eval_count": 4})
	eq([p.text, p.reasoning, p.finish_reason, p.tool_calls[0].raw], ["ok", "hmm", "stop", "{\"n\":1}"])
	eq(p.usage.output, 4)


func test_model_lists() -> void:
	eq(OpenAI.new(_profile()).parse_models({"data": [{"id": "a"}, {"id": "b"}]}), PackedStringArray(["a", "b"]))
	eq(Ollama.new(_profile()).parse_models({"models": [{"name": "q:7b"}]}), PackedStringArray(["q:7b"]))
	eq(Anthropic.new(_profile()).parse_models({"data": [{"id": "c"}]}), PackedStringArray(["c"]))


func test_error_descriptions() -> void:
	eq(Provider.describe_error('{"error": {"message": "bad key"}}'), "bad key")
	eq(Provider.describe_error('{"error": "model not found"}'), "model not found")
	eq(Provider.describe_error('[{"error": {"message": "gemini"}}]'), "gemini")
	eq(Provider.describe_error('{"detail": "vllm"}'), "vllm")
	eq(Provider.describe_error("<html>"), "<html>")
