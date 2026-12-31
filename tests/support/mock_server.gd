@tool
extends RefCounted
## In-process HTTP server that replays scripted responses and records requests.

var requests: Array[Dictionary] = []
## Each entry: {status, headers, chunks: [String|PackedByteArray], hang, drop, delay_frames}
## or a Callable(request) -> entry.
var responses := []
var port := 0
var _server := TCPServer.new()
var _connections: Array[Dictionary] = []


func start() -> void:
	_server.listen(0, "127.0.0.1")
	port = _server.get_local_port()
	(Engine.get_main_loop() as SceneTree).process_frame.connect(_poll)


func stop() -> void:
	(Engine.get_main_loop() as SceneTree).process_frame.disconnect(_poll)
	_server.stop()
	_connections.clear()


func url(path := "") -> String:
	return "http://127.0.0.1:%d%s" % [port, path]


func json(data: Variant, status := 200, headers := {}) -> void:
	responses.append({"status": status, "chunks": [JSON.stringify(data)], "headers": headers})


func sse(events: Array, chunk_size := 0) -> void:
	responses.append(sse_response(events, chunk_size))


static func sse_response(events: Array, chunk_size := 0) -> Dictionary:
	var body := ""
	for event in events:
		body += "data: %s\n\n" % (event if event is String else JSON.stringify(event))
	var bytes := body.to_utf8_buffer()
	var chunks := []
	if chunk_size <= 0:
		chunks.append(bytes)
	else:
		for i in range(0, bytes.size(), chunk_size):
			chunks.append(bytes.slice(i, i + chunk_size))
	return {"status": 200, "chunks": chunks, "headers": {"Content-Type": "text/event-stream"}}


## OpenAI-style streamed answer with optional tool calls: [[name, args], ...].
static func openai(text: String, calls := [], finish := "") -> Dictionary:
	var events := [{"choices": [{"index": 0, "delta": {"role": "assistant", "content": ""}}]}]
	for i in range(0, text.length(), 7):
		events.append({"choices": [{"index": 0, "delta": {"content": text.substr(i, 7)}}]})
	for i in calls.size():
		var raw: String = calls[i][1] if calls[i][1] is String else JSON.stringify(calls[i][1])
		events.append({"choices": [{"index": 0, "delta": {"tool_calls": [{"index": i, "id": "call_%d_%d" % [randi(), i], "type": "function", "function": {"name": calls[i][0], "arguments": ""}}]}}]})
		for j in range(0, raw.length(), 40):
			events.append({"choices": [{"index": 0, "delta": {"tool_calls": [{"index": i, "function": {"arguments": raw.substr(j, 40)}}]}}]})
	events.append({"choices": [{"index": 0, "delta": {}, "finish_reason": finish if finish != "" else ("tool_calls" if not calls.is_empty() else "stop")}]})
	events.append({"choices": [], "usage": {"prompt_tokens": 100, "completion_tokens": 20}})
	events.append("[DONE]")
	return sse_response(events)


func _poll() -> void:
	while _server.is_connection_available():
		_connections.append({"peer": _server.take_connection(), "buffer": PackedByteArray(), "state": "read", "queue": [], "wait": 0})
	for c in _connections.duplicate():
		var peer: StreamPeerTCP = c.peer
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_connections.erase(c)
			continue
		if c.state == "read":
			if peer.get_available_bytes() > 0:
				c.buffer.append_array(peer.get_data(peer.get_available_bytes())[1])
			_try_answer(c)
		elif c.state == "write":
			if c.wait > 0:
				c.wait -= 1
			elif c.queue.is_empty():
				if not c.hang:
					peer.disconnect_from_host()
					_connections.erase(c)
			else:
				var chunk: Variant = c.queue.pop_front()
				var bytes: PackedByteArray = chunk.to_utf8_buffer() if chunk is String else chunk
				peer.put_data(("%x\r\n" % bytes.size()).to_ascii_buffer())
				peer.put_data(bytes)
				peer.put_data("\r\n".to_ascii_buffer())
				if c.queue.is_empty() and not c.hang and not c.drop:
					peer.put_data("0\r\n\r\n".to_ascii_buffer())


func _try_answer(c: Dictionary) -> void:
	var text: String = c.buffer.get_string_from_utf8()
	var split := text.find("\r\n\r\n")
	if split < 0:
		return
	var head := text.left(split).split("\r\n")
	var headers := {}
	for line in head.slice(1):
		headers[line.get_slice(":", 0).to_lower()] = line.substr(line.find(":") + 1).strip_edges()
	var body := text.substr(split + 4)
	if body.to_utf8_buffer().size() < int(headers.get("content-length", "0")):
		return
	var request := {"method": head[0].get_slice(" ", 0), "path": head[0].get_slice(" ", 1), "headers": headers, "body": body, "json": JSON.parse_string(body) if body.begins_with("{") else null}
	requests.append(request)
	var response: Variant = responses.pop_front() if not responses.is_empty() else {"status": 500, "chunks": ["{\"error\": {\"message\": \"mock: no response scripted\"}}"]}
	if response is Callable:
		response = response.call(request)
	var out := "HTTP/1.1 %d X\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n" % response.get("status", 200)
	for key in response.get("headers", {}):
		out += "%s: %s\r\n" % [key, response.headers[key]]
	c.state = "write"
	c.hang = response.get("hang", false)
	c.drop = response.get("drop", false)
	c.wait = response.get("delay_frames", 0)
	if response.get("silent", false):
		c.hang = true
		return
	c.peer.put_data((out + "\r\n").to_utf8_buffer())
	c.queue = response.get("chunks", []).duplicate()
