extends "../support/test_case.gd"

const LlmClient := preload("res://addons/godot_agent/llm/llm_client.gd")
const Config := preload("res://addons/godot_agent/core/config.gd")
const MockServer := preload("../support/mock_server.gd")

const TOOLS := [{"name": "read_file", "description": "d", "parameters": {"type": "object", "properties": {"path": {"type": "string"}}}}]

var server: MockServer
var client: LlmClient
var profile: Dictionary
var shown := ""


func before_each() -> void:
	server = MockServer.new()
	server.start()
	client = LlmClient.new()
	client.retry_base_delay = 0.01
	shown = ""
	client.text_delta.connect(func(t): shown += t)
	profile = Config.new().add_profile({"base_url": server.url("/v1"), "model": "m"})


func after_each() -> void:
	server.stop()


func _chat(tools := TOOLS) -> Dictionary:
	return await client.chat(profile, "sys", [{"role": "user", "content": "hi"}], tools)


func test_streaming_text_and_tools() -> void:
	server.responses.append(MockServer.openai("Hello there, friend", [["read_file", {"path": "a"}]]))
	var result := await _chat()
	ok(result.ok, result.error)
	eq(result.message.content, "Hello there, friend")
	eq(shown, "Hello there, friend")
	eq(result.message.tool_calls[0].name, "read_file")
	eq(result.usage.input, 100)


func test_refused_request_is_saved_without_key() -> void:
	client.diagnostics_path = OS.get_temp_dir().path_join("godot_agent_test_%d/refused.txt" % Time.get_ticks_usec())
	profile.api_key = "secret-key-123"
	profile.extra_body = {"note": "secret-key-123"}
	server.json({"error": {"message": "invalid JSON request body"}}, 400)
	var result := await _chat()
	eq(result.details_file, client.diagnostics_path)
	var saved := FileAccess.get_file_as_string(client.diagnostics_path)
	for part in ["Status: 400", "invalid JSON request body", "\"content\":\"hi\""]:
		contains(saved, part)
	lacks(saved, "secret-key-123")
	DirAccess.remove_absolute(client.diagnostics_path)
	server.json({"error": {"message": "bad key"}}, 401)
	eq((await _chat()).details_file, "")
	ok(not FileAccess.file_exists(client.diagnostics_path))
	DirAccess.remove_absolute(client.diagnostics_path.get_base_dir())


func test_server_that_ignores_stream() -> void:
	server.json({"choices": [{"message": {"content": "plain"}, "finish_reason": "stop"}]})
	var result := await _chat()
	ok(result.ok, result.error)
	eq(result.message.content, "plain")


func test_non_streaming_profile() -> void:
	profile.stream = false
	server.json({"choices": [{"message": {"content": "x", "tool_calls": [{"id": "1", "function": {"name": "read_file", "arguments": "{}"}}]}, "finish_reason": "tool_calls"}]})
	var result := await _chat()
	eq(server.requests[0].json.has("stream"), false)
	eq(result.message.tool_calls.size(), 1)


func test_retries_transient_errors() -> void:
	server.json({"error": {"message": "busy"}}, 503)
	server.json({"error": {"message": "slow down"}}, 429, {"Retry-After": "0"})
	server.responses.append(MockServer.openai("ok"))
	var attempts := []
	client.retrying.connect(func(n, _d, _r): attempts.append(n))
	var result := await _chat()
	ok(result.ok, result.error)
	eq(attempts, [1, 2])


func test_does_not_retry_client_errors() -> void:
	server.json({"error": {"message": "invalid key"}}, 401)
	var result := await _chat()
	eq(server.requests.size(), 1)
	eq(result.error, "HTTP 401: invalid key")


func test_gives_up_after_max_retries() -> void:
	profile.max_retries = 1
	for i in 3:
		server.json({"error": "x"}, 500)
	ok(not (await _chat()).ok)
	eq(server.requests.size(), 2)


func test_midstream_error_is_not_retried() -> void:
	server.sse([{"choices": [{"delta": {"content": "part"}}]}, {"error": {"message": "crashed"}}])
	var result := await _chat()
	eq(result.error, "crashed")
	eq(server.requests.size(), 1)


func test_inline_tool_calls_in_native_mode() -> void:
	server.responses.append(MockServer.openai("Reading.\n<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"x\"}}</tool_call>"))
	var result := await _chat()
	eq(result.message.tool_calls[0].raw, "{\"path\":\"x\"}")
	eq(result.message.content, "Reading.")
	lacks(shown, "tool_call")


func test_text_tool_mode() -> void:
	profile.tool_mode = "text"
	server.responses.append(MockServer.openai("<tool_call>\n{\"name\": \"read_file\", \"arguments\": {\"path\": \"x\"}}\n</tool_call>"))
	var history := [
		{"role": "user", "content": "hi"},
		{"role": "assistant", "content": "", "tool_calls": [{"id": "1", "name": "read_file", "raw": "{}"}]},
		{"role": "tool", "tool_call_id": "1", "name": "read_file", "content": "data"},
	]
	var result := await client.chat(profile, "sys", history, TOOLS)
	eq(result.message.tool_calls[0].name, "read_file")
	var body: Dictionary = server.requests[0].json
	ok(not body.has("tools"))
	contains(body.messages[0].content, "read_file")
	contains(body.messages[2].content, "<tool_call>")
	eq(body.messages[3].role, "user")
	contains(body.messages[3].content, "<tool_result name=\"read_file\">\ndata")


func test_malformed_textual_call_is_surfaced() -> void:
	server.responses.append(MockServer.openai("<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": </tool_call>"))
	var result := await _chat()
	eq(result.message.tool_calls.size(), 1, "the agent must be able to report the mistake")


func test_ollama_ndjson() -> void:
	profile.api = "ollama"
	profile.base_url = server.url()
	server.responses.append({"chunks": ["{\"message\":{\"content\":\"a\"},\"done\":false}\n{\"mess", "age\":{\"content\":\"b\"},\"done\":true,\"done_reason\":\"length\"}"]})
	var result := await _chat()
	ok(result.ok, result.error)
	eq(result.message.content, "ab")
	eq(result.finish_reason, "length")


func test_anthropic_recovers_from_stale_thinking() -> void:
	profile.api = "anthropic"
	server.json({"type": "error", "error": {"type": "invalid_request_error", "message": "thinking blocks cannot be modified"}}, 400)
	server.sse([
		{"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
		{"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "ok"}},
		{"type": "content_block_stop", "index": 0},
		{"type": "message_delta", "delta": {"stop_reason": "end_turn"}},
	])
	var history := [
		{"role": "user", "content": "q"},
		{"role": "assistant", "content": "a", "wire": {"anthropic": [{"type": "thinking", "thinking": "x", "signature": "s"}, {"type": "text", "text": "a"}]}},
		{"role": "user", "content": "q2"},
	]
	var result := await client.chat(profile, "", history, [])
	ok(result.ok, result.error)
	eq(server.requests[1].json.messages[1].content.size(), 1)


func test_wrong_endpoint_is_explained() -> void:
	server.responses.append({"chunks": ["<html>hello</html>"]})
	var result := await _chat()
	contains(result.error, "base URL")


func test_list_models() -> void:
	server.json({"data": [{"id": "b"}, {"id": "a"}]})
	var result := await client.list_models(profile)
	eq(result.models, PackedStringArray(["a", "b"]))
	eq(server.requests[0].path, "/v1/models")
	server.json({"error": {"message": "no"}}, 403)
	contains((await client.list_models(profile)).error, "no")


func test_cancel_during_retry_wait() -> void:
	client.retry_base_delay = 30.0
	server.json({}, 503)
	var state := {}
	var run := func(): state["result"] = await _chat()
	client.retrying.connect(func(_a, _b, _c): client.cancel())
	run.call()
	await wait_for(func(): return state.has("result"))
	eq(state.result.error_kind, "cancelled")
