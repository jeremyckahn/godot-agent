extends "../support/test_case.gd"

const SseParser := preload("res://addons/godot_agent/llm/sse_parser.gd")
const LineBuffer := preload("res://addons/godot_agent/llm/line_buffer.gd")
const HttpStream := preload("res://addons/godot_agent/llm/http_stream.gd")
const MockServer := preload("../support/mock_server.gd")

var server: MockServer


func before_each() -> void:
	server = MockServer.new()
	server.start()


func after_each() -> void:
	server.stop()


func test_sse_for_all_chunkings() -> void:
	var bytes := ": comment\r\nevent: x\r\ndata: {\"t\":\"héllo 🎮\"}\r\n\r\ndata:a\ndata: b\n\ndata: tail".to_utf8_buffer()
	for size in range(1, bytes.size() + 1):
		var parser := SseParser.new()
		var out := PackedStringArray()
		for i in range(0, bytes.size(), size):
			out.append_array(parser.feed(bytes.slice(i, i + size)))
		out.append_array(parser.flush())
		eq(out, PackedStringArray(["{\"t\":\"héllo 🎮\"}", "a\nb", "tail"]), "chunk size %d" % size)


func test_line_buffer_flush() -> void:
	var buffer := LineBuffer.new()
	eq(buffer.feed("a\nb".to_utf8_buffer()), PackedStringArray(["a"]))
	eq(buffer.flush(), PackedStringArray(["b"]))
	eq(buffer.flush(), PackedStringArray())


func test_url_parsing() -> void:
	eq(HttpStream.parse_url("https://api.x.com/v1/chat?a=b"), {"tls": true, "host": "api.x.com", "port": 443, "path": "/v1/chat?a=b"})
	eq(HttpStream.parse_url("http://localhost:11434"), {"tls": false, "host": "localhost", "port": 11434, "path": "/"})
	eq(HttpStream.parse_url("http://[::1]:80/x").host, "::1")
	eq(HttpStream.parse_url("ftp://x"), {})
	eq(HttpStream.parse_url("localhost:80"), {})


func test_streams_chunks_as_they_arrive() -> void:
	server.responses.append({"chunks": ["one", "two", "three"]})
	var received := []
	var result := await HttpStream.new().request(HTTPClient.METHOD_POST, server.url("/x"), ["X-Test: 1"], "body é", func(c): received.append(c.get_string_from_utf8()))
	ok(result.ok, result.error)
	eq("".join(received), "onetwothree")
	eq(server.requests[0].body, "body é")
	eq(server.requests[0].headers["x-test"], "1")
	eq(server.requests[0].path, "/x")


func test_http_error_collects_body() -> void:
	server.responses.append({"status": 404, "chunks": ["nope"], "headers": {"Retry-After": "7"}})
	var result := await HttpStream.new().request(HTTPClient.METHOD_GET, server.url(), [], "", func(_c): fail("chunk callback must not run"))
	eq([result.ok, result.status, result.body, result.error_kind], [false, 404, "nope", "http"])
	eq(result.headers["retry-after"], "7")


func test_connection_refused() -> void:
	var result := await HttpStream.new().request(HTTPClient.METHOD_GET, "http://127.0.0.1:1/", [], "")
	eq(result.error_kind, "connect")
	contains(result.error, "127.0.0.1:1")


func test_cancel_and_timeout() -> void:
	server.responses.append({"chunks": ["x"], "hang": true})
	var http := HttpStream.new()
	var state := {}
	var run := func(): state["result"] = await http.request(HTTPClient.METHOD_GET, server.url(), [], "", func(_c): state["got"] = true)
	run.call()
	await wait_for(func(): return state.has("got"))
	http.cancel()
	await wait_for(func(): return state.has("result"))
	eq(state.result.error_kind, "cancelled")
	server.responses.append({"silent": true})
	var result := await HttpStream.new().request(HTTPClient.METHOD_GET, server.url(), [], "", Callable(), {"idle_timeout": 0.2})
	eq(result.error_kind, "timeout")
