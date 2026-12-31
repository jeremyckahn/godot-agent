@tool
extends AcceptDialog
## Edits LLM profiles and agent behavior.

const Config := preload("../core/config.gd")
const Style := preload("style.gd")
const LlmClient := preload("../llm/llm_client.gd")
const JsonUtil := preload("../core/json_util.gd")

const APIS := [["openai", "OpenAI-compatible"], ["anthropic", "Anthropic"], ["ollama", "Ollama (native)"]]
const EFFORTS := ["", "off", "low", "medium", "high", "xhigh", "max"]
const MODES := [
	[Config.MODE_ASK, "Ask before every change"],
	[Config.MODE_AUTO_EDIT, "Edit and run freely, ask before commands"],
	[Config.MODE_FULL_AUTO, "Never ask (full auto)"],
]

var config: Config
var fields := {}
var profile_list := ItemList.new()
var status := Label.new()
var _form := VBoxContainer.new()
var _current := ""
var _models := PopupMenu.new()
var _client: LlmClient
var _loading := false


func _init(p_config: Config) -> void:
	config = p_config
	title = "Godot Agent Settings"
	ok_button_text = "Save"
	add_cancel_button("Cancel")
	min_size = Vector2i(Style.px(760), Style.px(600))
	# Validation errors must keep the dialog open.
	dialog_hide_on_ok = false
	confirmed.connect(_on_save)
	canceled.connect(_on_cancel)
	var tabs := TabContainer.new()
	add_child(tabs)
	tabs.add_child(_build_profiles())
	tabs.add_child(_build_behavior())


func open() -> void:
	_client = null
	_working = config.profiles.duplicate(true)
	_active = config.general.active_profile
	_reload_list()
	_load_general()
	status.text = ""
	if is_inside_tree():
		popup_centered_clamped(min_size, 0.9)


## Edited copies; the configuration only changes on save.
var _working: Array[Dictionary] = []
var _active := ""


func _build_profiles() -> Control:
	var split := HSplitContainer.new()
	split.name = "Models"
	var left := VBoxContainer.new()
	left.custom_minimum_size.x = Style.px(190)
	split.add_child(left)
	var add := MenuButton.new()
	add.text = "Add Profile"
	add.icon = Style.icon(&"Add")
	add.flat = false
	for preset in Config.PRESETS:
		add.get_popup().add_item(preset.name)
	add.get_popup().index_pressed.connect(func(i): add_preset(Config.PRESETS[i]))
	left.add_child(add)
	profile_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	profile_list.item_selected.connect(_on_select)
	left.add_child(profile_list)
	var row := HBoxContainer.new()
	left.add_child(row)
	var duplicate_button := Button.new()
	duplicate_button.text = "Duplicate"
	duplicate_button.pressed.connect(_on_duplicate)
	row.add_child(duplicate_button)
	var remove := Button.new()
	remove.text = "Remove"
	remove.pressed.connect(_on_remove)
	row.add_child(remove)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	split.add_child(scroll)
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.add_theme_constant_override(&"margin_right", Style.px(12))
	margin.add_theme_constant_override(&"margin_left", Style.px(8))
	scroll.add_child(margin)
	margin.add_child(_form)
	_form.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	_line("name", "Name")
	_option("api", "API type", APIS.map(func(a): return a[1]))
	_line("base_url", "Base URL", "http://localhost:11434/v1")
	_line("api_key", "API key", "Empty for most local servers, or env:VARIABLE_NAME").secret = true
	_hint("Stored outside your project, in the editor's own config folder. Use env:NAME to read it from an environment variable.")
	var model := _line("model", "Model", "Model name")
	var fetch := Button.new()
	fetch.text = "List Models"
	fetch.pressed.connect(_on_fetch_models)
	model.get_parent().add_child(fetch)
	fetch.add_child(_models)
	_models.index_pressed.connect(func(i): _models_chosen(_models.get_item_text(i)))
	_number("context_window", "Context window (tokens)", 2048, 10000000, 1024)
	_hint("Must match what the server really provides. Use at least 16k, ideally 32k or more. Longer conversations are compacted automatically.")
	_check("vision", "Model can see images", "Sends screenshots to the model")
	_check("compact_tools", "Compact toolset", "Offers fewer tools; helps small models and small context windows")
	_option("tool_mode", "Tool calling", ["Native", "Text-based (for models without tool support)"])
	_form.add_child(HSeparator.new())
	_number("max_output_tokens", "Max output tokens", 0, 1000000, 256)
	_hint("0 uses the server's default.")
	_line("temperature", "Temperature", "Server default")
	_option("reasoning_effort", "Reasoning effort", EFFORTS.map(func(e): return "Default" if e == "" else e.capitalize()))
	_hint("Off makes thinking models such as Qwen3 answer right away, which is much faster on slow hardware. Claude models use their lowest setting instead.")
	_check("stream", "Stream responses", "Turn off for servers that cannot stream tool calls")
	_number("timeout", "Timeout (seconds)", 10, 7200, 10)
	_line("extra_headers", "Extra headers (JSON)", "{\"X-Title\": \"Godot\"}")
	_line("extra_body", "Extra request fields (JSON)", "{\"top_k\": 20, \"stream_options\": null}")
	_check("insecure_tls", "Allow insecure TLS", "Skips certificate checks, e.g. for a self-signed local server")
	var test := Button.new()
	test.text = "Test Connection"
	test.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	test.pressed.connect(_on_test)
	_form.add_child(test)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_form.add_child(status)
	return split


func _build_behavior() -> Control:
	var scroll := ScrollContainer.new()
	scroll.name = "Behavior"
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(column)
	var previous := _form
	_form = column
	_option("permission_mode", "Permissions", MODES.map(func(m): return m[1]))
	_hint("Scripts the agent writes can run code as soon as the game or an @tool script runs, so review them if you work with untrusted models or content.")
	_line("always_allow", "Always allowed tools", "Comma-separated tool names")
	_number("max_steps", "Steps per message", 1, 10000, 10)
	_check("auto_save_scenes", "Save edited scenes when finished", "")
	var label := Label.new()
	label.text = "Custom instructions"
	column.add_child(label)
	var edit := TextEdit.new()
	edit.custom_minimum_size.y = Style.px(180)
	edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	edit.placeholder_text = "Applied to every new chat in all projects. For project-specific rules, create res://AGENTS.md."
	fields["custom_instructions"] = edit
	column.add_child(edit)
	_form = previous
	return scroll


# --- Form helpers ---

func _row(label_text: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size.x = Style.px(190)
	row.add_child(label)
	_form.add_child(row)
	return row


func _line(key: String, label: String, placeholder := "") -> LineEdit:
	var edit := LineEdit.new()
	edit.placeholder_text = placeholder
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.text_changed.connect(func(_t): _store_form())
	_row(label).add_child(edit)
	fields[key] = edit
	return edit


func _number(key: String, label: String, low: float, high: float, step: float) -> void:
	var spin := SpinBox.new()
	spin.min_value = low
	spin.max_value = high
	spin.custom_arrow_step = step
	spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spin.value_changed.connect(func(_v): _store_form())
	_row(label).add_child(spin)
	fields[key] = spin


func _option(key: String, label: String, options: Array) -> void:
	var button := OptionButton.new()
	for option in options:
		button.add_item(option)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.fit_to_longest_item = false
	button.item_selected.connect(func(_i): _store_form())
	_row(label).add_child(button)
	fields[key] = button


func _check(key: String, label: String, tooltip: String) -> void:
	var box := CheckBox.new()
	box.text = label
	box.tooltip_text = tooltip
	box.toggled.connect(func(_on): _store_form())
	_form.add_child(box)
	fields[key] = box


func _hint(text: String) -> void:
	var label := Style.dim_label(text)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override(&"font_size", Style.px(11))
	_form.add_child(label)


# --- Profiles ---

func _reload_list() -> void:
	profile_list.clear()
	for profile in _working:
		var index := profile_list.add_item(profile.name)
		profile_list.set_item_metadata(index, profile.id)
	if _index_of(_active) < 0:
		_active = _working[0].id if not _working.is_empty() else ""
	_current = _active
	if _current != "":
		profile_list.select(_index_of(_current))
	_load_form()


func _index_of(id: String) -> int:
	for i in _working.size():
		if _working[i].id == id:
			return i
	return -1


func current_profile() -> Dictionary:
	var index := _index_of(_current)
	return _working[index] if index >= 0 else {}


func add_preset(preset: Dictionary) -> void:
	var scratch := Config.new()
	var profile := scratch.add_profile(preset)
	_working.append(profile)
	_active = profile.id
	_reload_list()


func _on_duplicate() -> void:
	if not current_profile().is_empty():
		var copy := current_profile().duplicate(true)
		copy.name += " (copy)"
		add_preset(copy)


func _on_remove() -> void:
	var index := _index_of(_current)
	if index >= 0:
		_working.remove_at(index)
		_active = ""
		_reload_list()


func _on_select(index: int) -> void:
	_current = profile_list.get_item_metadata(index)
	_active = _current
	status.text = ""
	_load_form()


func _load_form() -> void:
	var profile := current_profile()
	_form.visible = not profile.is_empty()
	if profile.is_empty():
		return
	_loading = true
	for key in ["name", "base_url", "api_key", "model"]:
		fields[key].text = profile[key]
	fields.temperature.text = "" if profile.temperature == null else str(profile.temperature)
	for key in ["extra_headers", "extra_body"]:
		fields[key].text = JsonUtil.stringify(profile[key]) if not profile[key].is_empty() else ""
	for key in ["context_window", "max_output_tokens", "timeout"]:
		fields[key].value = profile[key]
	for key in ["vision", "compact_tools", "stream", "insecure_tls"]:
		fields[key].button_pressed = profile[key]
	fields.api.select(maxi(0, APIS.map(func(a): return a[0]).find(profile.api)))
	fields.tool_mode.select(1 if profile.tool_mode == "text" else 0)
	fields.reasoning_effort.select(maxi(0, EFFORTS.find(profile.reasoning_effort)))
	_loading = false


## Copies the form into the edited profile. Invalid JSON is reported when saving.
func _store_form() -> void:
	var profile := current_profile()
	if _loading or profile.is_empty():
		return
	for key in ["name", "base_url", "api_key", "model"]:
		profile[key] = fields[key].text.strip_edges()
	profile.temperature = fields.temperature.text.to_float() if fields.temperature.text.is_valid_float() else null
	for key in ["extra_headers", "extra_body"]:
		var parsed := JsonUtil.parse(fields[key].text)
		if fields[key].text.strip_edges() == "":
			profile[key] = {}
		elif parsed.ok and parsed.value is Dictionary:
			profile[key] = parsed.value
	profile.context_window = int(fields.context_window.value)
	profile.max_output_tokens = int(fields.max_output_tokens.value)
	profile.timeout = float(fields.timeout.value)
	for key in ["vision", "compact_tools", "stream", "insecure_tls"]:
		profile[key] = fields[key].button_pressed
	profile.api = APIS[maxi(0, fields.api.selected)][0]
	profile.tool_mode = "text" if fields.tool_mode.selected == 1 else "native"
	profile.reasoning_effort = EFFORTS[maxi(0, fields.reasoning_effort.selected)]
	var index := _index_of(_current)
	profile_list.set_item_text(index, profile.name)


func _load_general() -> void:
	var general := config.general
	fields.permission_mode.select(maxi(0, MODES.map(func(m): return m[0]).find(general.permission_mode)))
	fields.always_allow.text = ", ".join(general.always_allow)
	fields.max_steps.value = general.max_steps
	fields.auto_save_scenes.button_pressed = general.auto_save_scenes
	fields.custom_instructions.text = general.custom_instructions


func _form_problem() -> String:
	if current_profile().is_empty():
		return ""
	for key in ["extra_headers", "extra_body"]:
		var text: String = fields[key].text.strip_edges()
		if text != "":
			var parsed := JsonUtil.parse(text)
			if not parsed.ok or not parsed.value is Dictionary:
				return "%s must be a JSON object." % key.capitalize()
	var temperature: String = fields.temperature.text.strip_edges()
	if temperature != "" and not temperature.is_valid_float():
		return "Temperature must be a number, or empty."
	return ""


func _on_save() -> void:
	var problem := _form_problem()
	if problem != "":
		_show_status(problem, true)
		return
	config.profiles = _working.duplicate(true)
	config.general.active_profile = _active
	config.general.permission_mode = MODES[maxi(0, fields.permission_mode.selected)][0]
	var allowed := []
	for name in fields.always_allow.text.split(",", false):
		allowed.append(name.strip_edges())
	config.general.always_allow = allowed
	config.general.max_steps = int(fields.max_steps.value)
	config.general.auto_save_scenes = fields.auto_save_scenes.button_pressed
	config.general.custom_instructions = fields.custom_instructions.text
	if config.save() != OK:
		_show_status("The settings could not be saved to %s." % config.path, true)
		return
	hide()


func _on_cancel() -> void:
	if _client:
		_client.cancel()


func _show_status(text: String, is_error: bool) -> void:
	status.text = text
	status.add_theme_color_override(&"font_color", Style.color(&"error_color" if is_error else &"success_color", Color.WHITE))


func _on_fetch_models() -> void:
	_show_status("Contacting the server…", false)
	_client = LlmClient.new()
	var result := await _client.list_models(current_profile())
	if not result.ok:
		_show_status(result.error, true)
		return
	_show_status("%d models available." % result.models.size(), false)
	_models.clear()
	for model in result.models:
		_models.add_item(model)
	if not result.models.is_empty() and visible:
		_models.popup(Rect2i(Vector2i(fields.model.get_screen_position()) + Vector2i(0, int(fields.model.size.y)), Vector2i(int(fields.model.size.x), Style.px(300))))


func _models_chosen(model: String) -> void:
	fields.model.text = model
	_store_form()


## Checks the whole path the agent depends on, including tool calling.
func _on_test() -> void:
	var profile := current_profile()
	var problem := _form_problem()
	if problem == "":
		problem = Config.validate_profile(profile)
	if problem != "":
		_show_status(problem, true)
		return
	_show_status("Sending a test message…", false)
	_client = LlmClient.new()
	var tool := {"name": "report_ready", "description": "Report that you are ready.", "parameters": {
		"type": "object", "properties": {"message": {"type": "string"}}, "required": ["message"]}}
	var started := Time.get_ticks_msec()
	var test_profile := profile.duplicate()
	test_profile.max_retries = 0
	var result := await _client.chat(test_profile, "You are being tested for tool use.",
			[{"role": "user", "content": "Call the report_ready tool with the message \"ready\"."}], [tool])
	if not result.ok:
		_show_status(result.error, true)
	elif result.message.get("tool_calls", []).is_empty():
		_show_status("Connected, but the model did not call a tool. The agent needs tool calling: try the text-based mode or another model.", true)
	else:
		_show_status("Works: connected and called a tool in %.1f s." % ((Time.get_ticks_msec() - started) / 1000.0), false)
