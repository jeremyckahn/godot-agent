@tool
extends "toolset.gd"
## Project settings, input map, autoloads, documentation, planning.

const JOY_BUTTONS := {
	"a": JOY_BUTTON_A, "b": JOY_BUTTON_B, "x": JOY_BUTTON_X, "y": JOY_BUTTON_Y, "back": JOY_BUTTON_BACK,
	"start": JOY_BUTTON_START, "left_stick": JOY_BUTTON_LEFT_STICK, "right_stick": JOY_BUTTON_RIGHT_STICK,
	"left_shoulder": JOY_BUTTON_LEFT_SHOULDER, "right_shoulder": JOY_BUTTON_RIGHT_SHOULDER,
	"dpad_up": JOY_BUTTON_DPAD_UP, "dpad_down": JOY_BUTTON_DPAD_DOWN, "dpad_left": JOY_BUTTON_DPAD_LEFT, "dpad_right": JOY_BUTTON_DPAD_RIGHT,
}
const JOY_AXES := {
	"left_x": JOY_AXIS_LEFT_X, "left_y": JOY_AXIS_LEFT_Y, "right_x": JOY_AXIS_RIGHT_X, "right_y": JOY_AXIS_RIGHT_Y,
	"trigger_left": JOY_AXIS_TRIGGER_LEFT, "trigger_right": JOY_AXIS_TRIGGER_RIGHT,
}
const MOUSE_BUTTONS := {
	"left": MOUSE_BUTTON_LEFT, "right": MOUSE_BUTTON_RIGHT, "middle": MOUSE_BUTTON_MIDDLE,
	"wheel_up": MOUSE_BUTTON_WHEEL_UP, "wheel_down": MOUSE_BUTTON_WHEEL_DOWN,
}


func register(r: Registry) -> void:
	r.add("get_project_info", "read", "Overview: name, main scene, window size, input actions, autoloads, global classes, open scenes.", {}, func(_a): return ok(describe_project()), {"core": true})
	r.add("get_project_settings", "read", "Read project settings by exact name, or list those whose name contains a filter.", {
		"names": list_arg("Exact names, e.g. display/window/size/viewport_width"), "filter": S,
	}, get_project_settings)
	r.add("set_project_settings", "edit", "Change project settings, e.g. application/run/main_scene, application/config/name, display/window/size/viewport_width, layer_names/2d_physics/layer_1, physics/2d/default_gravity. null restores the default.", {
		"settings*": obj_arg("Map of setting name to value"),
	}, set_project_settings, {"core": true})
	r.add("set_input_action", "edit", "Create, replace or remove an input action.", {
		"name*": S,
		"events": list_arg("Bindings such as \"key:Space\", \"key:Ctrl+S\", \"mouse:left\", \"joy_button:a\", \"joy_axis:left_x-\""),
		"deadzone": N, "remove": B,
	}, set_input_action, {"core": true})
	r.add("set_autoload", "edit", "Register a script or scene as a global singleton, or remove one.", {
		"name*": S, "path": S, "remove": B,
	}, set_autoload, {"core": true})
	r.add("get_class_docs", "read", "Methods, properties, signals and constants of an engine class or a script class of this project.", {
		"class*": str_arg("e.g. CharacterBody2D"), "filter": str_arg("Only members containing this text"), "inherited": bool_arg("Include inherited members"),
	}, get_class_docs, {"core": true})
	r.add("search_classes", "read", "Find engine classes and members by name.", {"query*": S}, search_classes)
	r.add("update_plan", "read", "Show the user your task list. Send the whole list every time; keep one step in_progress.", {
		"steps*": list_arg("", {"type": "object", "properties": {
			"step": S, "status": enum_arg(["pending", "in_progress", "done"])}, "required": ["step", "status"]}),
	}, update_plan, {"core": true})


static func describe_project() -> String:
	var lines := PackedStringArray()
	lines.append("Name: %s" % ProjectSettings.get_setting("application/config/name", ""))
	var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main.begins_with("uid://") and ResourceUID.has_id(ResourceUID.text_to_id(main)):
		main = ResourceUID.get_id_path(ResourceUID.text_to_id(main))
	lines.append("Main scene: %s" % (main if main != "" else "(not set)"))
	lines.append("Window: %dx%d, stretch mode %s, renderer %s" % [
		ProjectSettings.get_setting("display/window/size/viewport_width"), ProjectSettings.get_setting("display/window/size/viewport_height"),
		ProjectSettings.get_setting("display/window/stretch/mode"), ProjectSettings.get_setting("rendering/renderer/rendering_method")])
	var actions := PackedStringArray()
	var autoloads := PackedStringArray()
	for property in ProjectSettings.get_property_list():
		var name: String = property.name
		if name.begins_with("input/") and ProjectSettings.has_setting(name) and not name.begins_with("input/ui_") and not name.begins_with("input/spatial_editor/"):
			var value: Variant = ProjectSettings.get_setting(name)
			if value is Dictionary:
				actions.append("%s [%s]" % [name.trim_prefix("input/"), ", ".join(value.get("events", []).map(func(e): return e.as_text()))])
		elif name.begins_with("autoload/") and name != "autoload/GodotAgentRuntime" and ProjectSettings.has_setting(name):
			autoloads.append("%s=%s" % [name.trim_prefix("autoload/"), str(ProjectSettings.get_setting(name)).trim_prefix("*")])
	lines.append("Input actions: %s" % ("; ".join(actions) if not actions.is_empty() else "(only built-in ui_* actions)"))
	lines.append("Autoloads: %s" % (", ".join(autoloads) if not autoloads.is_empty() else "(none)"))
	var classes := PackedStringArray()
	for entry in ProjectSettings.get_global_class_list():
		if not entry.path.begins_with("res://addons/"):
			classes.append("%s (%s)" % [entry["class"], entry.path])
	if not classes.is_empty():
		lines.append("Script classes: %s" % ", ".join(classes))
	if Engine.is_editor_hint():
		lines.append("Open scenes: %s" % ", ".join(EditorInterface.get_open_scenes()))
	return "\n".join(lines)


func get_project_settings(args: Dictionary) -> Dictionary:
	var out := {}
	for name in args.get("names", []):
		out[name] = Codec.to_json(ProjectSettings.get_setting(name)) if ProjectSettings.has_setting(name) else "(no such setting)"
	if args.get("names", []).is_empty():
		for property in ProjectSettings.get_property_list():
			if ProjectSettings.has_setting(property.name) and property.name.containsn(args.get("filter", "")):
				out[property.name] = Codec.to_json(ProjectSettings.get_setting(property.name), 1)
				if out.size() >= 150:
					out["..."] = "more settings; use a narrower filter"
					break
	return ok(pretty(out))


func set_project_settings(args: Dictionary) -> Dictionary:
	var infos := {}
	for property in ProjectSettings.get_property_list():
		infos[property.name] = property
	var pending := {}
	for name: String in args.settings:
		var json: Variant = args.settings[name]
		if not name.contains("/"):
			return fail("'%s' is not a setting name; expected section/key." % name)
		if name.begins_with("input/") or name.begins_with("autoload/"):
			return fail("Use set_input_action or set_autoload for '%s'." % name)
		if json == null:
			pending[name] = ProjectSettings.property_get_revert(name) if infos.has(name) else null
			continue
		if not infos.has(name):
			if name.get_slice("/", 0) in ["application", "display", "rendering", "physics", "audio", "gui", "debug", "input_devices"]:
				var similar := infos.keys().filter(func(k): return k.similarity(name) > 0.75)
				# Several real settings are only listed once they have been changed.
				if not similar.is_empty():
					return fail("Unknown setting '%s'. Similar: %s" % [name, ", ".join(similar.slice(0, 6))])
			pending[name] = JsonUtil.normalize(json)
			continue
		var converted := Codec.from_json(json, infos[name], ProjectSettings.get_setting(name))
		if converted.error != "":
			return fail("%s: %s" % [name, converted.error])
		if name == "application/run/main_scene" and not ResourceLoader.exists(str(converted.value)):
			return fail("Main scene '%s' does not exist." % converted.value)
		pending[name] = converted.value
	for name in pending:
		ProjectSettings.set_setting(name, pending[name])
	var error := ctx.save_project_settings()
	return fail(error) if error != "" else ok("Updated: %s" % pretty(args.settings))


func set_input_action(args: Dictionary) -> Dictionary:
	var name: String = args.name.strip_edges()
	if name == "" or RegEx.create_from_string("[/:\"=\\\\]").search(name):
		return fail("Invalid action name '%s'." % args.name)
	var key := "input/" + name
	if args.get("remove", false):
		if not ProjectSettings.has_setting(key):
			return fail("There is no action '%s'." % name)
		ProjectSettings.set_setting(key, null)
	else:
		var events := []
		for binding in args.get("events", []):
			var parsed := parse_binding(binding)
			if parsed.error != "":
				return fail(parsed.error)
			events.append(parsed.event)
		if events.is_empty():
			return fail("Pass at least one event.")
		ProjectSettings.set_setting(key, {"deadzone": args.get("deadzone", 0.2), "events": events})
	var error := ctx.save_project_settings()
	if error != "":
		return fail(error)
	return ok("Removed action '%s'." % name if args.get("remove", false) else "Action '%s' is bound to: %s" % [name, ", ".join(args.events)])


## Parses "key:Space" and friends. Returns {event, error}.
static func parse_binding(text: String) -> Dictionary:
	var kind := text.get_slice(":", 0).strip_edges().to_lower() if text.contains(":") else "key"
	var value := text.substr(text.find(":") + 1).strip_edges() if text.contains(":") else text.strip_edges()
	match kind:
		"key":
			var code := OS.find_keycode_from_string(value)
			if code & KEY_CODE_MASK == KEY_NONE:
				var aliases := {"esc": KEY_ESCAPE, "return": KEY_ENTER, "control": KEY_CTRL, "arrow_left": KEY_LEFT, "arrow_right": KEY_RIGHT,
					"arrow_up": KEY_UP, "arrow_down": KEY_DOWN, "del": KEY_DELETE, "spacebar": KEY_SPACE}
				code = aliases.get(value.to_lower().replace(" ", "_"), KEY_NONE)
			if code & KEY_CODE_MASK == KEY_NONE:
				return {"event": null, "error": "Unknown key '%s'. Use names such as A, Space, Left, Shift, Escape, F1." % value}
			var event := InputEventKey.new()
			# Physical codes keep WASD in place on non-QWERTY layouts.
			event.physical_keycode = (code & KEY_CODE_MASK) as Key
			event.shift_pressed = bool(code & KEY_MASK_SHIFT)
			event.ctrl_pressed = bool(code & KEY_MASK_CTRL)
			event.alt_pressed = bool(code & KEY_MASK_ALT)
			event.meta_pressed = bool(code & KEY_MASK_META)
			event.device = -1
			return {"event": event, "error": ""}
		"mouse":
			if MOUSE_BUTTONS.has(value.to_lower()):
				var click := InputEventMouseButton.new()
				click.button_index = MOUSE_BUTTONS[value.to_lower()]
				click.device = -1
				return {"event": click, "error": ""}
			return {"event": null, "error": "Unknown mouse button '%s'. Options: %s." % [value, ", ".join(MOUSE_BUTTONS.keys())]}
		"joy_button":
			if JOY_BUTTONS.has(value.to_lower()):
				var button := InputEventJoypadButton.new()
				button.button_index = JOY_BUTTONS[value.to_lower()]
				button.device = -1
				return {"event": button, "error": ""}
			return {"event": null, "error": "Unknown gamepad button '%s'. Options: %s." % [value, ", ".join(JOY_BUTTONS.keys())]}
		"joy_axis":
			var axis := value.to_lower().trim_suffix("+").trim_suffix("-")
			if JOY_AXES.has(axis):
				var motion := InputEventJoypadMotion.new()
				motion.axis = JOY_AXES[axis]
				motion.axis_value = -1.0 if value.ends_with("-") else 1.0
				motion.device = -1
				return {"event": motion, "error": ""}
			return {"event": null, "error": "Unknown axis '%s'. Options: %s, followed by + or -." % [value, ", ".join(JOY_AXES.keys())]}
	return {"event": null, "error": "Unknown binding '%s'. Use key:, mouse:, joy_button: or joy_axis:." % text}


func set_autoload(args: Dictionary) -> Dictionary:
	var name: String = args.name
	var key := "autoload/" + name
	if name == "GodotAgentRuntime":
		return fail("This autoload belongs to the agent.")
	if args.get("remove", false):
		if not ProjectSettings.has_setting(key):
			return fail("There is no autoload '%s'." % name)
		ProjectSettings.set_setting(key, null)
	else:
		if not name.is_valid_ascii_identifier() or ClassDB.class_exists(name):
			return fail("'%s' is not usable as an autoload name: it must be an identifier that is not an engine class." % name)
		for entry in ProjectSettings.get_global_class_list():
			if entry["class"] == name:
				return fail("'%s' is already a class_name in %s. Remove the class_name or choose another autoload name." % [name, entry.path])
		var target := ctx.resolve_path(args.get("path", ""))
		if target.error != "" or not ResourceLoader.exists(target.path):
			return fail("The autoload file '%s' does not exist." % args.get("path", ""))
		ProjectSettings.set_setting(key, "*" + target.path)
	var error := ctx.save_project_settings()
	return fail(error) if error != "" else ok("Removed autoload '%s'." % name if args.get("remove", false) else "Autoload '%s' is available globally." % name)


func get_class_docs(args: Dictionary) -> Dictionary:
	var requested: String = args["class"].strip_edges()
	var name := preload("class_renames.gd").current(requested)
	var filter: String = args.get("filter", "")
	var lines := PackedStringArray()
	if not ClassDB.class_exists(name):
		for entry in ProjectSettings.get_global_class_list():
			if entry["class"] == name:
				var script: Script = load(entry.path)
				lines.append("%s extends %s (%s)" % [name, entry.base, entry.path])
				_describe_members(lines, script.get_script_property_list(), script.get_script_method_list(), script.get_script_signal_list(), filter)
				return ok("\n".join(lines))
		var similar := Array(ClassDB.get_class_list()).filter(func(c): return c.similarity(name) > 0.6 or c.containsn(name) and name.length() > 3)
		return fail("There is no class '%s'.%s" % [name, " Similar: %s" % ", ".join(similar.slice(0, 10)) if not similar.is_empty() else " Built-in types such as Vector2 or Array are not listed here."])
	if name != requested:
		lines.append("%s is called %s in Godot 4." % [requested, name])
	var chain := PackedStringArray()
	var parent := ClassDB.get_parent_class(name)
	while parent != "":
		chain.append(parent)
		parent = ClassDB.get_parent_class(parent)
	lines.append("%s < %s%s" % [name, " < ".join(chain), "" if ClassDB.can_instantiate(name) else " (abstract or singleton)"])
	var own_only: bool = not args.get("inherited", false)
	_describe_members(lines, ClassDB.class_get_property_list(name, own_only), ClassDB.class_get_method_list(name, own_only), ClassDB.class_get_signal_list(name, own_only), filter)
	for group in ClassDB.class_get_enum_list(name, own_only):
		var constants := ClassDB.class_get_enum_constants(name, group, own_only)
		if filter == "" or group.containsn(filter) or Array(constants).any(func(c): return c.containsn(filter)):
			lines.append("enum %s: %s" % [group, ", ".join(Array(constants).map(func(c): return "%s=%d" % [c, ClassDB.class_get_integer_constant(name, c)]))])
	if lines.size() == 1:
		lines.append("No matching members." + (" Try inherited=true." if own_only else ""))
	return ok("\n".join(lines))


static func _describe_members(lines: PackedStringArray, properties: Array, methods: Array, signals: Array, filter: String) -> void:
	for p in properties:
		if p.usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP | PROPERTY_USAGE_INTERNAL) or filter != "" and not p.name.containsn(filter):
			continue
		var line := "var %s: %s" % [p.name, _type_name(p)]
		if p.hint == PROPERTY_HINT_ENUM and p.type == TYPE_INT:
			line += " {%s}" % p.hint_string
		lines.append(line)
	for m in methods:
		if filter != "" and not m.name.containsn(filter) or m.name.begins_with("@"):
			continue
		# Accessors duplicate the properties above.
		if filter == "" and (m.name.begins_with("set_") or m.name.begins_with("get_") or m.name.begins_with("is_")) \
				and properties.any(func(p): return p.name == m.name.trim_prefix("set_").trim_prefix("get_").trim_prefix("is_")):
			continue
		var args := PackedStringArray()
		var first_default: int = m.args.size() - m.default_args.size()
		for i in m.args.size():
			args.append("%s: %s%s" % [m.args[i].name, _type_name(m.args[i]), " = %s" % var_to_str(m.default_args[i - first_default]) if i >= first_default else ""])
		if m.flags & METHOD_FLAG_VARARG:
			args.append("...")
		var result := _type_name(m["return"]) if m["return"].type != TYPE_NIL or m["return"].usage & PROPERTY_USAGE_NIL_IS_VARIANT else "void"
		lines.append("%sfunc %s(%s) -> %s" % ["virtual " if m.flags & METHOD_FLAG_VIRTUAL else "static " if m.flags & METHOD_FLAG_STATIC else "", m.name, ", ".join(args), result])
	for s in signals:
		if filter == "" or s.name.containsn(filter):
			lines.append("signal %s(%s)" % [s.name, ", ".join(s.args.map(func(a): return "%s: %s" % [a.name, _type_name(a)]))])


static func _type_name(info: Dictionary) -> String:
	if info.type == TYPE_NIL:
		return "Variant"
	if info.type == TYPE_OBJECT:
		return str(info.class_name) if info.class_name != &"" else (info.hint_string if info.hint_string != "" else "Object")
	if info.type == TYPE_INT and info.class_name != &"":
		return str(info.class_name)
	if info.type == TYPE_ARRAY and info.hint_string != "" and not info.hint_string.contains(":"):
		return "Array[%s]" % info.hint_string
	return type_string(info.type)


func search_classes(args: Dictionary) -> Dictionary:
	var out := PackedStringArray()
	var classes := Array(ClassDB.get_class_list())
	classes.sort()
	for c: String in classes:
		if c.containsn(args.query):
			out.append("class %s < %s" % [c, ClassDB.get_parent_class(c)])
	for c: String in classes:
		if out.size() > 80:
			break
		for m in ClassDB.class_get_method_list(c, true):
			if m.name.containsn(args.query):
				out.append("%s.%s()" % [c, m.name])
		for p in ClassDB.class_get_property_list(c, true):
			if p.name.containsn(args.query) and not p.usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP):
				out.append("%s.%s" % [c, p.name])
		for s in ClassDB.class_get_signal_list(c, true):
			if s.name.containsn(args.query):
				out.append("%s signal %s" % [c, s.name])
	return ok("\n".join(out.slice(0, 80)) if not out.is_empty() else "No matches.")


func update_plan(args: Dictionary) -> Dictionary:
	var plan := []
	for entry in args.steps:
		var status := str(entry.get("status", "pending"))
		plan.append({"step": str(entry.get("step", "")), "status": status if status in ["pending", "in_progress", "done"] else "pending"})
	ctx.set_plan.call(plan)
	return ok("Plan updated: %d of %d done." % [plan.filter(func(p): return p.status == "done").size(), plan.size()])
