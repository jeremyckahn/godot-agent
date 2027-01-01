@tool
extends Logger
## Collects engine messages. Shared by the editor (script diagnostics) and the running
## game (output shown to the agent). Callbacks may come from any thread.

const MAX_ENTRIES := 1000

var _mutex := Mutex.new()
var _entries: Array[Dictionary] = []
var _next_id := 1


func _log_message(message: String, error: bool) -> void:
	_add({"level": "error" if error else "print", "text": message.trim_suffix("\n"), "file": "", "line": 0, "stack": ""})


func _log_error(function: String, file: String, line: int, code: String, rationale: String,
		_editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
	var stack := ""
	for backtrace in script_backtraces:
		if not backtrace.is_empty():
			stack += backtrace.format(0, 4)
			# Engine errors point into C++; the script frame is what can be fixed.
			if not file.begins_with("res://"):
				file = backtrace.get_frame_file(0)
				line = backtrace.get_frame_line(0)
			break
	_add({
		"level": "warning" if error_type == ERROR_TYPE_WARNING else "error",
		"text": rationale if rationale != "" else code, "file": file, "line": line, "stack": stack,
		"function": function,
	})


func _add(entry: Dictionary) -> void:
	_mutex.lock()
	entry["id"] = _next_id
	_next_id += 1
	_entries.append(entry)
	if _entries.size() > MAX_ENTRIES:
		_entries = _entries.slice(-MAX_ENTRIES)
	_mutex.unlock()


## Id of the newest entry; pass it to [method since] later.
func mark() -> int:
	_mutex.lock()
	var id := _next_id - 1
	_mutex.unlock()
	return id


func since(id: int) -> Array[Dictionary]:
	_mutex.lock()
	var out: Array[Dictionary] = _entries.filter(func(e): return e.id > id)
	_mutex.unlock()
	return out


static func format_entry(entry: Dictionary) -> String:
	if entry.level == "print":
		return entry.text
	var where := " (%s:%d)" % [entry.file, entry.line] if entry.file != "" else ""
	var out := "%s: %s%s" % [entry.level.to_upper(), entry.text, where]
	if entry.stack != "":
		out += "\n" + str(entry.stack).strip_edges(false, true)
	return out
