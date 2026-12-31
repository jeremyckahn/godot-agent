@tool
extends RefCounted
## Base class for wire formats. One instance handles one request: it builds the HTTP
## request, consumes the streamed payloads, and accumulates a neutral response.
##
## Neutral message format:
##   {role: "user", content, images?: [{mime, data}]}
##   {role: "assistant", content, reasoning?, tool_calls?: [{id, name, raw}], wire?: {...}}
##   {role: "tool", tool_call_id, name, content, is_error?, images?}

const JsonUtil := preload("../core/json_util.gd")

var profile: Dictionary
var text := ""
var reasoning := ""
var tool_calls: Array[Dictionary] = []
## Provider-specific data echoed back verbatim on later requests.
var wire := {}
var finish_reason := ""
var usage := {"input": 0, "output": 0, "cached": 0}
var error := ""


func _init(p_profile: Dictionary) -> void:
	profile = p_profile


## Returns {url, headers: PackedStringArray, body: Dictionary}.
func build_request(_system: String, _messages: Array, _tools: Array) -> Dictionary:
	return {}


## Returns {url, headers} for listing models.
func build_models_request() -> Dictionary:
	return {}


func parse_models(_data: Variant) -> PackedStringArray:
	return PackedStringArray()


## True when the stream is newline-delimited JSON rather than SSE.
func uses_ndjson() -> bool:
	return false


## Consumes one JSON payload; returns {text, reasoning, tool} deltas.
func handle_event(_data: Dictionary) -> Dictionary:
	return {}


## Consumes a complete, non-streamed response body.
func handle_full(_data: Dictionary) -> void:
	pass


func base_url() -> String:
	return str(profile.get("base_url", "")).strip_edges().trim_suffix("/")


## API key with `env:NAME` indirection resolved.
func api_key() -> String:
	var key := str(profile.get("api_key", "")).strip_edges()
	if key.begins_with("env:"):
		return OS.get_environment(key.substr(4).strip_edges())
	return key


func headers_with(defaults: Dictionary) -> PackedStringArray:
	var merged := {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
	merged.merge(defaults, true)
	var extra: Variant = profile.get("extra_headers", {})
	if extra is Dictionary:
		for key in extra:
			# Header names are case-insensitive, so replace rather than duplicate.
			for existing in merged.keys():
				if str(existing).to_lower() == str(key).to_lower():
					merged.erase(existing)
			if extra[key] != null:
				merged[str(key)] = str(extra[key])
	var out := PackedStringArray()
	for key in merged:
		out.append("%s: %s" % [key, str(merged[key]).replace("\r", "").replace("\n", "")])
	return out


## Applies the user's extra body fields. A null value removes the field, which lets
## users drop parameters that a particular server rejects.
func apply_extra_body(body: Dictionary) -> Dictionary:
	var extra: Variant = profile.get("extra_body", {})
	if extra is Dictionary:
		_merge_into(body, extra)
	return body


static func _merge_into(target: Dictionary, extra: Dictionary) -> void:
	for key in extra:
		if extra[key] == null:
			target.erase(key)
		elif extra[key] is Dictionary and target.get(key) is Dictionary:
			_merge_into(target[key], extra[key])
		else:
			target[key] = extra[key]


## Extracts a readable message from an error body in any of the common shapes.
static func describe_error(body: String) -> String:
	var parsed := JsonUtil.parse(body)
	if parsed.ok:
		var data: Variant = parsed.value
		if data is Array and not data.is_empty():
			data = data[0]
		if data is Dictionary:
			var err: Variant = data.get("error", data)
			if err is Dictionary:
				for key in ["message", "detail", "error", "type"]:
					if err.get(key) is String:
						return err[key]
				return JsonUtil.stringify(err)
			return str(err)
	return body.strip_edges().left(500)


static func new_call_id() -> String:
	return "call_%08x%08x" % [randi(), randi()]


## Merges adjacent user messages: several chat templates require strict alternation.
static func merge_user_messages(messages: Array) -> Array:
	var out := []
	for message: Dictionary in messages:
		if message.role == "user" and not out.is_empty() and out[-1].role == "user":
			var merged: Dictionary = out[-1].duplicate()
			merged.content = (str(merged.content) + "\n\n" + str(message.content)).strip_edges()
			merged["images"] = merged.get("images", []) + message.get("images", [])
			out[-1] = merged
		else:
			out.append(message)
	return out
