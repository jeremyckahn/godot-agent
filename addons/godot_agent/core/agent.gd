@tool
extends RefCounted
## The agent loop: sends the conversation to the model, runs the tools it asks for,
## and repeats until the model answers without calling a tool.
##
## Session messages use the neutral format of llm/provider.gd plus these fields:
##   display: text shown in the UI when it differs from `content`
##   turn: checkpoint id (user messages that start a turn)
##   kind: "summary" marks a compaction; earlier messages are no longer sent

signal running_changed(running: bool)
signal message_added(message: Dictionary)
signal stream_started
signal text_delta(text: String)
signal reasoning_delta(text: String)
signal tool_delta(name: String, received_chars: int)
signal tool_started(call: Dictionary, args: Dictionary)
signal tool_finished(call: Dictionary, result: Dictionary)
signal approval_requested(approval: Approval)
signal plan_changed(plan: Array)
signal usage_changed(usage: Dictionary, context_tokens: int)
signal status_changed(text: String)
signal notice(text: String, is_error: bool)
signal turn_finished(reason: String)

const JsonUtil := preload("json_util.gd")
const Config := preload("config.gd")
const SessionStore := preload("session_store.gd")
const Checkpoints := preload("checkpoints.gd")
const LlmClient := preload("../llm/llm_client.gd")
const ToolRegistry := preload("../tools/tool_registry.gd")

const COMPACT_AT := 0.8
const REPEAT_LIMIT := 3
const CANCEL_GRACE_MSEC := 3000
const IMAGE_TOKENS := 1200
const CONTEXT_ERRORS := ["context length", "context_length", "context window", "context size", "maximum context",
	"too many tokens", "prompt is too long", "exceeds the available context", "input is too long", "exceed_context"]

const COMPACT_PROMPT := """The conversation is about to exceed your context window. Write a summary that lets you continue without the earlier messages. Reply with text only and do not call tools. Include:
1. What the user asked for, including constraints and preferences.
2. What is done: files, scenes, node paths, input actions, autoloads, with exact names.
3. Key decisions and facts learned about the project.
4. Current state: what works, open errors, and what was verified.
5. The exact next steps."""


class Approval extends RefCounted:
	signal resolved
	var call: Dictionary
	var args: Dictionary
	var category := ""
	var preview := {}
	## "allow", "always" or "deny"
	var decision := ""
	var feedback := ""

	func resolve(p_decision: String, p_feedback := "") -> void:
		if decision == "":
			decision = p_decision
			feedback = p_feedback
			resolved.emit()


var config: Config
var store: SessionStore
var checkpoints: Checkpoints
var registry: ToolRegistry
var client := LlmClient.new()
var session := SessionStore.new_session()
var running := false
var cancelled := false
var pending_approval: Approval

## Returns the system prompt for a new session.
var system_prompt_provider := func() -> String: return ""
## Returns text about the current editor state, attached to each user message.
var state_provider := func() -> String: return ""
## Awaited after each turn, e.g. to save scenes.
var turn_cleanup := func() -> void: pass

var _queue: Array[Dictionary] = []
var _last_signature := ""
var _repeats := 0
var _failures := {}  # signature of a failed call -> how often it failed in this run
## Tokens of the request behind the latest response, and how many messages it covered.
var _measured := {"tokens": 0, "messages": 0}
var _pending_note := ""


func _init(p_config: Config, p_registry: ToolRegistry, p_store: SessionStore = null, p_checkpoints: Checkpoints = null) -> void:
	config = p_config
	registry = p_registry
	store = p_store
	checkpoints = p_checkpoints
	client.text_delta.connect(func(t): text_delta.emit(t))
	client.reasoning_delta.connect(func(t): reasoning_delta.emit(t))
	client.tool_delta.connect(func(n, c): tool_delta.emit(n, c))
	client.retrying.connect(func(attempt, delay, reason):
		status_changed.emit("Retrying in %d s (attempt %d): %s" % [ceili(delay), attempt, str(reason).left(160)]))


func new_session() -> void:
	_replace_session(SessionStore.new_session())


func open_session(id: String) -> bool:
	var loaded := store.load_session(id) if store else {}
	if loaded.is_empty():
		return false
	_replace_session(loaded)
	_close_open_calls("Interrupted: the editor was closed before this tool finished.")
	return true


func _replace_session(value: Dictionary) -> void:
	assert(not running)
	session = value
	_queue.clear()
	_measured = {"tokens": 0, "messages": 0}
	_pending_note = ""
	plan_changed.emit(session.plan)
	usage_changed.emit(session.usage, 0)


## Sends a user message. While the agent is running the message is queued and delivered
## after the current tool calls, which lets the user steer without stopping it.
func send(text: String, images: Array = [], attachments := "") -> void:
	var content := text
	if attachments != "":
		content += "\n\n" + attachments
	if running:
		_queue.append({"role": "user", "content": content, "display": text, "images": images})
		notice.emit("Your message will be delivered after the current step.", false)
		return
	var problem := Config.validate_profile(config.active_profile())
	if problem != "":
		notice.emit(problem, true)
		return
	_set_running(true)
	if session.system == "":
		session.system = system_prompt_provider.call()
	if session.title == "":
		session.title = text.strip_edges().split("\n")[0].left(60)
	if _pending_note != "":
		content += "\n\n" + _pending_note
		_pending_note = ""
	var state: String = state_provider.call()
	if state != "":
		content += "\n\n<editor_state>\n%s\n</editor_state>" % state
	var turn := "t%d" % session.messages.size()
	if checkpoints:
		checkpoints.begin(session.id, turn)
	_append({"role": "user", "content": content, "display": text, "images": images, "turn": turn})
	var reason := await _run()
	await turn_cleanup.call()
	_save()
	_set_running(false)
	turn_finished.emit(reason)


## Stops as soon as possible. The conversation stays valid and can be continued.
func cancel() -> void:
	if not running:
		return
	cancelled = true
	client.cancel()
	if pending_approval:
		pending_approval.resolve("deny", "Cancelled.")


## Restores all files changed since the user message with the given turn id.
func revert_from(turn: String) -> PackedStringArray:
	if running or checkpoints == null:
		return PackedStringArray()
	var turns := []
	for message in session.messages:
		if message.has("turn") and (message.turn == turn or not turns.is_empty()):
			turns.append(message.turn)
	var changed := checkpoints.revert(session.id, turns)
	if not changed.is_empty():
		_pending_note = "<note>The user reverted your file changes since an earlier message. These files were restored: %s. Read them again before editing.</note>" % ", ".join(changed)
	return changed


func set_plan(plan: Array) -> void:
	session.plan = plan
	plan_changed.emit(plan)


func _set_running(value: bool) -> void:
	running = value
	cancelled = false
	running_changed.emit(value)


func _append(message: Dictionary) -> void:
	session.messages.append(message)
	_save()
	message_added.emit(message)


func _save() -> void:
	if store:
		var err := store.save(session)
		if err != OK:
			push_warning("Godot Agent: could not save the conversation (%s)." % error_string(err))


## Messages that are still part of the model's context.
func active_messages() -> Array:
	var start := 0
	for i in session.messages.size():
		if session.messages[i].get("kind", "") == "summary":
			start = i
	return session.messages.slice(start)


func _run() -> String:
	_last_signature = ""
	_repeats = 0
	_failures.clear()
	var recovered_overflow := false
	var length_stops := 0
	var step := 0
	while step < int(config.general.max_steps):
		step += 1
		var profile := config.active_profile()
		var tools := registry.definitions(profile.get("compact_tools", false))
		if context_tokens(tools) > int(profile.context_window) * COMPACT_AT and active_messages().size() > 2:
			await _compact(profile, tools)
			if cancelled:
				return _stopped()
		status_changed.emit("Thinking…")
		stream_started.emit()
		var response := await client.chat(profile, session.system, active_messages(), tools)
		if cancelled:
			return _stopped()
		if not response.ok:
			if not recovered_overflow and _is_context_error(response.error) and active_messages().size() > 1:
				recovered_overflow = true
				notice.emit("The conversation exceeded the model's context window; compacting it.", false)
				_append_summary(_mechanical_summary())
				continue
			var details: String = response.get("details_file", "")
			notice.emit(response.error + ("\nThe refused request was saved to %s. It contains this chat, but no API key." % details if details != "" else ""), true)
			return "error"
		var message: Dictionary = response.message
		for key in response.usage:
			session.usage[key] = int(session.usage.get(key, 0)) + int(response.usage[key])
		_append(message)
		if response.usage.input > 0:
			_measured = {"tokens": response.usage.input + response.usage.output, "messages": session.messages.size()}
		usage_changed.emit(session.usage, context_tokens(tools))

		var calls: Array = message.get("tool_calls", [])
		var truncated: bool = response.finish_reason == "length"
		for i in calls.size():
			# When the output limit cuts a response off, its last call is incomplete.
			await _handle_call(calls[i], truncated and i == calls.size() - 1)
			if cancelled:
				_close_open_calls("Cancelled by the user.")
				return _stopped()
		var had_queue := _deliver_queue()
		if calls.is_empty():
			if truncated and length_stops < 3:
				length_stops += 1
				_append({"role": "user", "content": "Your reply was cut off by the output limit. Continue exactly where you stopped.", "display": ""})
				continue
			if not had_queue:
				if str(message.get("content", "")).strip_edges() == "":
					notice.emit("The model finished without writing a reply. Send \"continue\" to let it go on.", false)
				elif response.get("incomplete", false):
					notice.emit("The connection ended without an end marker, so this reply may be cut off. Send \"continue\" to let the model go on.", false)
				return "done"
	notice.emit("Stopped after %d steps. Send \"continue\" to keep going, or raise the limit in the settings." % step, false)
	return "limit"


func _stopped() -> String:
	_deliver_queue()
	notice.emit("Stopped.", false)
	return "cancelled"


func _deliver_queue() -> bool:
	var any := not _queue.is_empty()
	for message in _queue:
		_append(message)
	_queue.clear()
	return any


## Every tool call needs a result, or the next request is rejected.
func _close_open_calls(reason: String) -> void:
	var answered := {}
	for message in session.messages:
		if message.role == "tool":
			answered[message.tool_call_id] = true
	# Only the latest assistant message can have unanswered calls.
	for i in range(session.messages.size() - 1, -1, -1):
		var message: Dictionary = session.messages[i]
		if message.role == "assistant":
			for call in message.get("tool_calls", []):
				if not answered.has(call.id):
					_append({"role": "tool", "tool_call_id": call.id, "name": call.name, "content": reason, "is_error": true})
			return


func _handle_call(call: Dictionary, truncated: bool) -> void:
	var result: Dictionary
	var args := {}
	var tool: Dictionary = registry.tools.get(call.name, {})
	if truncated:
		result = ToolRegistry.failure("Not executed: your output was cut off by the output token limit, so the arguments are incomplete. Send smaller pieces, for example create the file with write_file and extend it with edit_file.")
	elif tool.is_empty():
		result = ToolRegistry.failure("Unknown tool '%s'. Available tools: %s" % [call.name, ", ".join(registry.tools.keys())])
	else:
		var parsed := JsonUtil.parse_object_lenient(call.raw)
		if not parsed.ok:
			result = ToolRegistry.failure("The arguments are not valid JSON: %s. Send the call again with corrected JSON." % parsed.error)
		else:
			var checked := registry.validate(tool, parsed.value)
			args = checked.args
			if checked.error != "":
				result = ToolRegistry.failure(checked.error)
	tool_started.emit(call, args)
	if result.is_empty():
		result = await _execute(call, tool, args)
	var signature: String = call.name + call.raw + str(result.get("is_error", false)) + str(result.content).md5_text()
	_repeats = _repeats + 1 if signature == _last_signature else 1
	_last_signature = signature
	if _repeats >= REPEAT_LIMIT:
		result.content += "\n\nNote: you have made this identical call %d times in a row with the same result. Try a different approach." % _repeats
	elif result.get("is_error", false):
		# Models also go in circles between two or three calls that all fail.
		_failures[signature] = int(_failures.get(signature, 0)) + 1
		if _failures[signature] > 1:
			result.content += "\n\nNote: this exact call already failed with this error before. Change it according to the message."
	var message := {"role": "tool", "tool_call_id": call.id, "name": call.name, "content": _limit(result.content)}
	if result.get("is_error", false):
		message["is_error"] = true
	if not result.get("images", []).is_empty():
		if config.active_profile().get("vision", false):
			message["images"] = result.images
		else:
			message.content += "\n(The current model profile has no vision enabled, so the image itself is not shown to you.)"
	_append(message)
	tool_finished.emit(call, result)


func _execute(call: Dictionary, tool: Dictionary, args: Dictionary) -> Dictionary:
	if not config.is_allowed(call.name, tool.category):
		var approval := Approval.new()
		approval.call = call
		approval.args = args
		approval.category = tool.category
		if tool.preview.is_valid():
			approval.preview = tool.preview.call(args)
		pending_approval = approval
		status_changed.emit("Waiting for your approval…")
		approval_requested.emit(approval)
		if approval.decision == "":
			await approval.resolved
		pending_approval = null
		if cancelled:
			return ToolRegistry.failure("Cancelled by the user.")
		if approval.decision == "always":
			if not call.name in config.general.always_allow:
				config.general.always_allow.append(call.name)
				config.save()
		elif approval.decision != "allow":
			var text := "The user declined this action."
			if approval.feedback != "":
				text += " They said: " + approval.feedback
			return ToolRegistry.failure(text + " Do not retry it unchanged; adapt or ask.")
	status_changed.emit("Running %s…" % call.name)
	var result: Variant = await _call_handler(tool.handler, args)
	if not result is Dictionary or not result.has("content"):
		# A script error inside a handler aborts it and yields null.
		return ToolRegistry.failure("The tool failed with an internal error. Check get_editor_log for details.")
	return result


## Awaits the handler, but gives up on it some time after the user pressed Stop, so that a
## tool that never returns cannot block the agent.
func _call_handler(handler: Callable, args: Dictionary) -> Variant:
	var state := {"done": false, "result": null}
	(func():
		state.result = await handler.call(args)
		state.done = true).call()
	var give_up := 0
	while not state.done:
		if cancelled:
			if give_up == 0:
				give_up = Time.get_ticks_msec() + CANCEL_GRACE_MSEC
			elif Time.get_ticks_msec() > give_up:
				return ToolRegistry.failure("Cancelled by the user.")
		await (Engine.get_main_loop() as SceneTree).process_frame
	return state.result


func _limit(text: String) -> String:
	var window := int(config.active_profile().get("context_window", 32768))
	var limit := clampi(int(window * 0.6), 2000, 60000) # Characters: roughly 15% of the window.
	if text.length() <= limit:
		return text
	return text.left(int(limit * 0.7)) + "\n\n[... %d characters omitted; request a narrower range ...]\n\n" % (text.length() - limit) + text.right(int(limit * 0.3))


# --- Context management ---

static func estimate_tokens(message: Dictionary) -> int:
	var chars := str(message.get("content", "")).length() + str(message.get("reasoning", "")).length()
	for call in message.get("tool_calls", []):
		chars += call.raw.length() + call.name.length() + 20
	return int(chars / 3.5) + 8 + message.get("images", []).size() * IMAGE_TOKENS


## Current context size: measured by the server where possible, estimated otherwise.
func context_tokens(tools: Array) -> int:
	var total := 0
	var from := 0
	var active := active_messages()
	var offset: int = session.messages.size() - active.size()
	if _measured.tokens > 0 and _measured.messages > offset:
		total = _measured.tokens
		from = _measured.messages - offset
	else:
		total = int((session.system.length() + JsonUtil.stringify(tools).length()) / 3.5)
	for i in range(from, active.size()):
		total += estimate_tokens(active[i])
	return total


func _compact(profile: Dictionary, tools: Array) -> void:
	status_changed.emit("Compacting the conversation…")
	var messages := active_messages()
	messages.append({"role": "user", "content": COMPACT_PROMPT})
	var quiet := LlmClient.new()
	var main := client
	client = quiet # So that cancel() reaches this request.
	var response := await quiet.chat(profile, session.system, messages, tools)
	client = main
	if cancelled:
		return
	var summary := ""
	if response.ok:
		summary = str(response.message.get("content", "")).strip_edges()
		for key in response.usage:
			session.usage[key] = int(session.usage.get(key, 0)) + int(response.usage[key])
	_append_summary(summary if summary != "" else _mechanical_summary())
	notice.emit("Compacted the conversation to free up context.", false)


func _append_summary(summary: String) -> void:
	var request := ""
	for message in session.messages:
		if message.role == "user" and message.has("turn"):
			request = message.display
	var plan := "\n".join(session.plan.map(func(t): return "[%s] %s" % [t.status, t.step]))
	var content := "The earlier conversation was replaced by this summary.\n\n<summary>\n%s\n</summary>\n\nThe user's latest request, verbatim:\n<request>\n%s\n</request>" % [summary, request.left(8000)]
	if plan != "":
		content += "\n\nCurrent plan:\n" + plan
	content += "\n\nContinue the work from where it stopped. Re-read files before editing them."
	_append({"role": "user", "kind": "summary", "content": content, "display": summary})


## Fallback used when the model cannot summarize, e.g. because the context is already full.
func _mechanical_summary() -> String:
	var budget := int(int(config.active_profile().get("context_window", 32768)) * 0.8)
	var lines := PackedStringArray()
	var active := active_messages()
	for i in range(active.size() - 1, -1, -1):
		var message: Dictionary = active[i]
		var line := "%s: %s" % [message.role, str(message.get("display", message.get("content", ""))).left(600)]
		for call in message.get("tool_calls", []):
			line += "\n  called %s %s" % [call.name, call.raw.left(200)]
		budget -= line.length()
		if budget < 0:
			break
		lines.append(line)
	lines.reverse()
	return "\n".join(lines)


static func _is_context_error(text: String) -> bool:
	var lower := text.to_lower()
	return CONTEXT_ERRORS.any(func(e): return lower.contains(e))
