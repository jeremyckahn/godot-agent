@tool
extends RefCounted
## Cancellable streaming HTTP request built on HTTPClient. HTTPRequest cannot be used
## because it only delivers the body once it is complete.

const FRAME_BUDGET_MSEC := 10
## How long to wait for the connection to close once the reply is complete.
const CLOSING_SECONDS := 3.0

## What a chunk callback may return to say that the body is ending.
enum Body { MORE, ENDING, DONE }

## Optional proxy for non-local hosts, taken from the editor settings.
static var proxy_host := ""
static var proxy_port := -1

var _cancelled := false


func cancel() -> void:
	_cancelled = true


## Performs the request. [param on_chunk] receives each PackedByteArray of a 2xx body. It may
## return a Body value: some servers keep the connection open after a complete reply.
## Returns {ok, status, headers, body, error, error_kind} where error_kind is one of
## "", "cancelled", "url", "connect", "timeout", "dropped", "http". The body is only
## collected for non-2xx responses or when no callback is given.
## Options: connect_timeout, idle_timeout (seconds), insecure_tls (bool).
func request(method: int, url: String, headers: PackedStringArray, body: String,
		on_chunk := Callable(), options := {}) -> Dictionary:
	var result := {"ok": false, "status": 0, "headers": {}, "body": "", "error": "", "error_kind": ""}
	var target := parse_url(url)
	if target.is_empty():
		return _fail(result, "url", "Invalid URL: '%s'. It must start with http:// or https://." % url)

	var client := HTTPClient.new()
	client.read_chunk_size = 65536
	var tls: TLSOptions = null
	if target.tls:
		tls = TLSOptions.client_unsafe() if options.get("insecure_tls", false) else TLSOptions.client()
	if proxy_host != "" and proxy_port > 0 and not is_local_host(target.host):
		client.set_http_proxy(proxy_host, proxy_port)
		client.set_https_proxy(proxy_host, proxy_port)
	if client.connect_to_host(target.host, target.port, tls) != OK:
		return _fail(result, "connect", "Could not connect to %s:%d." % [target.host, target.port])

	var where := "%s:%d" % [target.host, target.port]
	var deadline := _deadline(float(options.get("connect_timeout", 30.0)))
	while client.get_status() in [HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING]:
		client.poll()
		if _cancelled:
			return _abort(client, result)
		if Time.get_ticks_msec() > deadline:
			client.close()
			return _fail(result, "timeout", "Timed out connecting to %s." % where)
		await _frame()
	match client.get_status():
		HTTPClient.STATUS_CONNECTED:
			pass
		HTTPClient.STATUS_CANT_RESOLVE:
			return _fail(result, "connect", "Could not resolve host '%s'." % target.host)
		HTTPClient.STATUS_TLS_HANDSHAKE_ERROR:
			return _fail(result, "connect", "TLS handshake with %s failed. For a self-signed certificate, enable 'Allow insecure TLS' in the profile." % where)
		_:
			return _fail(result, "connect", "Could not connect to %s. Is the server running?" % where)

	if client.request(method, target.path, headers, body) != OK:
		return _fail(result, "connect", "Could not send the request to %s." % where)
	var idle := float(options.get("idle_timeout", 600.0))
	deadline = _deadline(idle)
	while client.get_status() == HTTPClient.STATUS_REQUESTING:
		client.poll()
		if _cancelled:
			return _abort(client, result)
		if Time.get_ticks_msec() > deadline:
			client.close()
			return _fail(result, "timeout", "%s did not respond within %d seconds." % [where, idle])
		await _frame()
	if not client.has_response():
		client.close()
		return _fail(result, "dropped", "%s closed the connection without responding." % where)

	result.status = client.get_response_code()
	for header in client.get_response_headers():
		var colon := header.find(":")
		if colon > 0:
			result.headers[header.substr(0, colon).to_lower()] = header.substr(colon + 1).strip_edges()
	var success: bool = result.status >= 200 and result.status < 300
	var collected := PackedByteArray()
	var expected := client.get_response_body_length()
	var received := 0
	var state := Body.MORE
	deadline = _deadline(idle)
	while client.get_status() == HTTPClient.STATUS_BODY:
		var frame_end := Time.get_ticks_msec() + FRAME_BUDGET_MSEC
		while client.get_status() == HTTPClient.STATUS_BODY and Time.get_ticks_msec() < frame_end:
			client.poll()
			if client.get_status() != HTTPClient.STATUS_BODY:
				break
			var chunk := client.read_response_body_chunk()
			if chunk.is_empty():
				break
			received += chunk.size()
			deadline = _deadline(idle)
			if success and on_chunk.is_valid():
				var answer: Variant = on_chunk.call(chunk)
				if answer is int:
					state = answer
				if state == Body.ENDING:
					deadline = _deadline(minf(idle, CLOSING_SECONDS))
			else:
				collected.append_array(chunk)
			if _cancelled or state == Body.DONE:
				break
		if _cancelled:
			return _abort(client, result)
		if state == Body.DONE or state == Body.ENDING and Time.get_ticks_msec() > deadline:
			client.close()
			result.ok = true
			return result
		if Time.get_ticks_msec() > deadline:
			client.close()
			return _fail(result, "timeout", "%s stopped sending data for %d seconds." % [where, idle])
		if client.get_status() == HTTPClient.STATUS_BODY:
			await _frame()
	var ended := client.get_status()
	client.close()
	result.body = collected.get_string_from_utf8()
	if expected > 0 and received < expected or ended == HTTPClient.STATUS_CONNECTION_ERROR and expected >= 0:
		return _fail(result, "dropped", "The connection to %s was lost during the response." % where)
	if not success:
		return _fail(result, "http", "HTTP %d" % result.status)
	result.ok = true
	return result


static func is_local_host(host: String) -> bool:
	return host in ["localhost", "::1"] or host.begins_with("127.") or host.begins_with("192.168.") \
			or host.begins_with("10.") or host.ends_with(".local")


## Splits a URL into {tls, host, port, path}; empty when invalid.
static func parse_url(url: String) -> Dictionary:
	var m := RegEx.create_from_string("^(https?)://(\\[[^\\]]+\\]|[^/:?#]+)(?::(\\d+))?([/?][^#]*)?").search(url.strip_edges())
	if m == null:
		return {}
	var tls := m.get_string(1) == "https"
	var path := m.get_string(4)
	if path.is_empty():
		path = "/"
	elif path.begins_with("?"):
		path = "/" + path
	return {
		"tls": tls,
		"host": m.get_string(2).trim_prefix("[").trim_suffix("]"),
		"port": int(m.get_string(3)) if m.get_string(3) != "" else (443 if tls else 80),
		"path": path,
	}


static func _deadline(seconds: float) -> int:
	return Time.get_ticks_msec() + int(seconds * 1000.0)


static func _frame() -> Signal:
	return (Engine.get_main_loop() as SceneTree).process_frame


func _abort(client: HTTPClient, result: Dictionary) -> Dictionary:
	client.close()
	return _fail(result, "cancelled", "Cancelled.")


static func _fail(result: Dictionary, kind: String, message: String) -> Dictionary:
	result.error = message
	result.error_kind = kind
	return result
