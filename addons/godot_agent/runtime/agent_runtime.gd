extends Node
## Autoload that lets the editor agent observe and drive the running game. It only acts
## when the game was started from the editor, and removes itself otherwise.

const LogCapture := preload("log_capture.gd")
const Codec := preload("../tools/variant_codec.gd")
const CHANNEL := "godot_agent"

var _log: LogCapture
var _sent := 0


func _enter_tree() -> void:
	if Engine.is_editor_hint() or not EngineDebugger.is_active():
		queue_free()
		return
	process_mode = Node.PROCESS_MODE_ALWAYS
	_log = LogCapture.new()
	OS.add_logger(_log)
	EngineDebugger.register_message_capture(CHANNEL, _on_message)
	EngineDebugger.send_message(CHANNEL + ":hello", [OS.get_process_id()])


func _exit_tree() -> void:
	if _log:
		_flush()
		# A thread sends the messages. Let it finish before the game closes the connection.
		OS.delay_msec(50)
		OS.remove_logger(_log)
		EngineDebugger.unregister_message_capture(CHANNEL)


func _process(_delta: float) -> void:
	_flush()


func _flush() -> void:
	var entries := _log.since(_sent)
	if entries.is_empty():
		return
	_sent = entries[-1].id
	EngineDebugger.send_message(CHANNEL + ":log", [entries.slice(-200)])


func _on_message(message: String, data: Array) -> bool:
	if message.trim_prefix(CHANNEL + ":") != "request":
		return false
	_answer(data[0], data[1], data[2])
	return true


func _answer(id: int, method: String, params: Dictionary) -> void:
	var result: Variant = null
	match method:
		"ping": result = {}
		"tree": result = _tree(params)
		"inspect": result = _inspect(params)
		"screenshot": result = await _screenshot(params)
		"input": result = await _input_sequence(params)
	if not result is Dictionary:
		result = {"error": "The request failed inside the game; see the game output."}
	EngineDebugger.send_message(CHANNEL + ":response", [id, result])


func _find(path: String) -> Node:
	var scene := get_tree().current_scene
	if path in ["", "."]:
		return scene
	if path == "/root":
		return get_tree().root
	var node: Node = null
	if path.begins_with("/"):
		node = get_tree().root.get_node_or_null(path)
	elif scene:
		node = scene.get_node_or_null(path)
	if node == null:
		node = get_tree().root.get_node_or_null(path)
	if node == null and not path.contains("/"):
		node = get_tree().root.find_child(path, true, false)
	return node


func _tree(params: Dictionary) -> Dictionary:
	var root := _find(params.get("node", "."))
	if root == null:
		return {"error": "No node at '%s'." % params.get("node", ".")}
	var lines := PackedStringArray()
	_describe(root, 0, int(params.get("depth", 6)), lines)
	return {"text": "\n".join(lines)}


func _describe(node: Node, level: int, depth: int, lines: PackedStringArray) -> void:
	if lines.size() >= 300:
		return
	var line := "%s%s (%s)" % ["  ".repeat(level), node.name, node.get_class()]
	if node is Node2D or node is Control:
		line += " pos=%s" % node.position.round()
	elif node is Node3D:
		line += " pos=%s" % node.position.snappedf(0.01)
	if node is CanvasItem or node is Node3D:
		if not node.visible:
			line += " hidden"
	if (node is Label or node is Button) and node.text != "":
		line += " text=%s" % JSON.stringify(node.text.left(60))
	lines.append(line)
	if level < depth:
		var shown := 0
		for child in node.get_children():
			if child == self:
				continue
			shown += 1
			if shown > 40:
				lines.append("%s... %d more children" % ["  ".repeat(level + 1), node.get_child_count() - 40])
				break
			_describe(child, level + 1, depth, lines)


func _inspect(params: Dictionary) -> Dictionary:
	var node := _find(params.get("node", "."))
	if node == null:
		return {"error": "No node at '%s'." % params.get("node", ".")}
	var out := {"node": str(node.get_path()), "class": node.get_class()}
	var errors := PackedStringArray()
	for key in params.get("set", {}):
		var error := Codec.assign(node, key, params.set[key], get_tree().current_scene)
		if error != "":
			errors.append(error)
	var names: Array = params.get("properties", [])
	if not names.is_empty():
		out["properties"] = {}
		for name in names:
			out.properties[name] = Codec.to_json(node.get_indexed(NodePath(str(name)).get_as_property_path() if not str(name).contains(":") else NodePath(str(name))), 1)
	elif not params.has("expression") and not params.has("set"):
		out["properties"] = Codec.changed_properties(node, 1)
		if node.get_script() is Script:
			for property in node.get_property_list():
				if property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
					out.properties[property.name] = Codec.to_json(node.get(property.name), 1)
	if str(params.get("expression", "")) != "":
		var expression := Expression.new()
		if expression.parse(params.expression, ["tree", "scene"]) != OK:
			errors.append("Expression: " + expression.get_error_text())
		else:
			var value: Variant = expression.execute([get_tree(), get_tree().current_scene], node, false)
			if expression.has_execute_failed():
				errors.append("Expression: " + expression.get_error_text())
			else:
				out["result"] = Codec.to_json(value, 2)
	if not errors.is_empty():
		out["error"] = "; ".join(errors)
	return out


func _screenshot(params: Dictionary) -> Dictionary:
	if DisplayServer.get_name() == "headless":
		return {"error": "The game runs headless, so there is nothing to capture."}
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if image == null or image.is_empty():
		return {"error": "The viewport returned no image."}
	var error := image.save_png(params.path)
	return {"error": error_string(error)} if error != OK else {"width": image.get_width(), "height": image.get_height()}


## Plays back input steps in order. Presses are held for `duration` seconds.
func _input_sequence(params: Dictionary) -> Dictionary:
	var done := PackedStringArray()
	for step: Dictionary in params.get("steps", []):
		var duration := clampf(float(step.get("duration", 0.1)), 0.0, 30.0)
		if step.has("actions") or step.has("action"):
			var actions: Array = step.get("actions", [step.get("action")])
			for action in actions:
				if not InputMap.has_action(str(action)):
					return {"error": "Unknown input action '%s'. Actions: %s" % [action,
						", ".join(InputMap.get_actions().filter(func(a): return not str(a).begins_with("ui_")))]}
				_send_action(str(action), true)
			await _wait(duration)
			for action in actions:
				_send_action(str(action), false)
			done.append("%s %.2fs" % [" + ".join(actions.map(str)), duration])
		elif step.has("key"):
			var code := OS.find_keycode_from_string(str(step.key))
			if code == KEY_NONE:
				return {"error": "Unknown key '%s'." % step.key}
			_send_key(code, true)
			await _wait(duration)
			_send_key(code, false)
			done.append("key %s" % step.key)
		elif step.has("text"):
			for character: String in str(step.text):
				var typed := InputEventKey.new()
				typed.unicode = character.unicode_at(0)
				typed.pressed = true
				Input.parse_input_event(typed)
			done.append("text")
		elif step.has("click") or step.has("move"):
			var point: Array = step.get("click", step.get("move"))
			var position := Vector2(float(point[0]), float(point[1]))
			var motion := InputEventMouseMotion.new()
			motion.position = position
			motion.global_position = position
			_push_mouse(motion)
			if step.has("click"):
				var button: int = {"left": MOUSE_BUTTON_LEFT, "right": MOUSE_BUTTON_RIGHT, "middle": MOUSE_BUTTON_MIDDLE}.get(step.get("button", "left"), MOUSE_BUTTON_LEFT)
				_send_click(position, button, true)
				await _wait(duration)
				_send_click(position, button, false)
			done.append("mouse %s" % position)
		elif step.has("wait"):
			await _wait(clampf(float(step.wait), 0.0, 30.0))
			done.append("wait")
		else:
			return {"error": "Unknown input step: %s" % JSON.stringify(step)}
	await _wait(0.05)
	return {"text": ", ".join(done)}


func _send_action(action: String, pressed: bool) -> void:
	# Both paths are needed: the event reaches _input() callbacks, and Input state
	# serves polling through Input.is_action_pressed().
	var event := InputEventAction.new()
	event.action = action
	event.pressed = pressed
	Input.parse_input_event(event)


func _send_key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = pressed
	if code < KEY_SPECIAL:
		event.unicode = OS.get_keycode_string(code).to_lower().unicode_at(0) if code != KEY_SPACE else 32
	Input.parse_input_event(event)


func _send_click(position: Vector2, button: int, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position = position
	event.global_position = position
	event.button_index = button as MouseButton
	event.button_mask = (1 << (button - 1)) if pressed else 0
	event.pressed = pressed
	_push_mouse(event)


## Positions are in viewport coordinates, matching what screenshots show.
func _push_mouse(event: InputEventMouse) -> void:
	get_viewport().push_input(event, true)


func _wait(seconds: float) -> void:
	# Real time, so that a paused or slowed-down game cannot stall the agent.
	await get_tree().create_timer(maxf(seconds, 0.001), true, false, true).timeout
