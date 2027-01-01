@tool
extends EditorDebuggerPlugin
## Editor side of the connection to the running game.

signal _responded(id: int)

const LogCapture := preload("log_capture.gd")
const CHANNEL := "godot_agent"
const MAX_ENTRIES := 2000

## Output of the most recent run.
var entries: Array[Dictionary] = []
var connected := false
var _session_id := -1
var _next_request := 1
var _responses := {}


func _has_capture(capture: String) -> bool:
	return capture == CHANNEL


func _setup_session(session_id: int) -> void:
	var session := get_session(session_id)
	session.started.connect(func():
		if not connected:
			entries.clear())
	session.stopped.connect(func():
		if _session_id == session_id:
			connected = false
			_session_id = -1)


func _capture(message: String, data: Array, session_id: int) -> bool:
	match message.trim_prefix(CHANNEL + ":"):
		"hello":
			connected = true
			_session_id = session_id
		"log":
			for entry in data[0]:
				entries.append(entry)
			if entries.size() > MAX_ENTRIES:
				entries = entries.slice(-MAX_ENTRIES)
		"response":
			_responses[data[0]] = data[1]
			_responded.emit(data[0])
		_:
			return false
	return true


func is_paused() -> bool:
	var session := get_session(_session_id) if _session_id >= 0 else null
	return session != null and session.is_breaked()


## Sends a request to the game and waits for its answer: a Dictionary, with `error` set
## on failure.
func request(method: String, params: Dictionary, timeout := 10.0) -> Dictionary:
	if not connected:
		return {"error": "The game is not running. Start it with run_project."}
	if is_paused():
		return {"error": "The game is paused in the debugger (breakpoint or error). Stop it with stop_project, fix the problem, and run it again."}
	var id := _next_request
	_next_request += 1
	get_session(_session_id).send_message(CHANNEL + ":request", [id, method, params])
	var deadline := Time.get_ticks_msec() + int(timeout * 1000.0)
	while not _responses.has(id):
		if not connected:
			return {"error": "The game stopped before answering."}
		if is_paused():
			return {"error": "The game hit a breakpoint or error and is paused in the debugger."}
		if Time.get_ticks_msec() > deadline:
			return {"error": "The game did not answer within %d seconds. It may be frozen." % timeout}
		await (Engine.get_main_loop() as SceneTree).process_frame
	var response: Dictionary = _responses[id]
	_responses.erase(id)
	return response


func format_output(only_errors := false, limit := 200) -> String:
	var lines := PackedStringArray()
	var last := ""
	var repeats := 0
	for entry in entries:
		if only_errors and entry.level == "print":
			continue
		var line := LogCapture.format_entry(entry)
		if line == last:
			repeats += 1
			continue
		if repeats > 0:
			lines.append("  (repeated %d more times)" % repeats)
			repeats = 0
		last = line
		lines.append(line)
	if repeats > 0:
		lines.append("  (repeated %d more times)" % repeats)
	if lines.size() > limit:
		# Startup errors usually cause the later ones, so keep both ends.
		var head := lines.slice(0, limit / 2)
		head.append("... %d lines omitted ..." % (lines.size() - limit))
		head.append_array(lines.slice(-limit / 2))
		lines = head
	return "\n".join(lines)


func error_count() -> int:
	return entries.filter(func(e): return e.level == "error").size()
