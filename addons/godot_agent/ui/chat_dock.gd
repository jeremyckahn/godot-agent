@tool
extends PanelContainer
## The chat panel.

const Agent := preload("../core/agent.gd")
const Config := preload("../core/config.gd")
const SettingsDialog := preload("settings_dialog.gd")
const Style := preload("style.gd")
const Views := preload("message_views.gd")

const EXAMPLES := [
	"Build a small 2D platformer with a player, a level and coins to collect",
	"Explain how this project is structured",
	"Run the game and fix any errors",
]
const SPINNER := ["◐", "◓", "◑", "◒"]

var agent: Agent
var config: Config
var settings: SettingsDialog

var input := TextEdit.new()
var send_button := Button.new()
var stop_button := Button.new()
var profile_button := OptionButton.new()
var mode_button := OptionButton.new()
var transcript := VBoxContainer.new()
var scroll := ScrollContainer.new()
var status_label := Label.new()
var usage_label := Label.new()
var title_label := Label.new()
var plan_box := VBoxContainer.new()
var plan_header := Button.new()
var attachments_box := HFlowContainer.new()
var history_menu := MenuButton.new()

var _welcome: Control
var _stream: Views.AssistantView
var _tools := {}
var _attachments: Array[Dictionary] = []
var _follow := true
var _status := ""
var _progress_at := 0  # when something last arrived or changed
var _revert_dialog := ConfirmationDialog.new()
var _revert_turn := ""


func _init(p_agent: Agent) -> void:
	agent = p_agent
	config = agent.config
	name = "Agent"
	custom_minimum_size = Vector2(Style.px(300), Style.px(300))
	settings = SettingsDialog.new(config)
	add_child(settings)
	add_child(_revert_dialog)
	_revert_dialog.confirmed.connect(_on_revert_confirmed)
	_build()
	agent.running_changed.connect(_on_running_changed)
	agent.message_added.connect(_on_message_added)
	agent.stream_started.connect(_on_stream_started)
	agent.text_delta.connect(func(t): if _stream: _stream.add_text(t))
	agent.reasoning_delta.connect(func(t): if _stream: _stream.add_reasoning(t))
	agent.tool_delta.connect(func(tool, count): _set_status("Writing %s… (%d characters)" % [str(tool).capitalize(), count]))
	agent.tool_started.connect(_on_tool_started)
	agent.tool_finished.connect(_on_tool_finished)
	agent.approval_requested.connect(_on_approval_requested)
	agent.plan_changed.connect(_show_plan)
	agent.status_changed.connect(_set_status)
	agent.text_delta.connect(func(_t): _note_progress())
	agent.reasoning_delta.connect(func(_t): _note_progress())
	agent.notice.connect(func(text, is_error): _add(Views.NoticeView.new(text, is_error)))
	agent.usage_changed.connect(_show_usage)
	config.changed.connect(refresh_config)
	refresh_config()
	rebuild()


func _build() -> void:
	add_theme_stylebox_override(&"panel", Style.box(Color.TRANSPARENT, Color.TRANSPARENT, 4))
	var column := VBoxContainer.new()
	add_child(column)

	var bar := HBoxContainer.new()
	column.add_child(bar)
	var new_button := Style.icon_button(&"Add", "New chat", "+")
	new_button.pressed.connect(new_chat)
	bar.add_child(new_button)
	history_menu.icon = Style.icon(&"History")
	history_menu.text = "" if history_menu.icon else "History"
	history_menu.tooltip_text = "Previous chats"
	history_menu.about_to_popup.connect(_fill_history)
	history_menu.get_popup().index_pressed.connect(_on_history_selected)
	bar.add_child(history_menu)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_label.clip_text = true
	bar.add_child(title_label)
	profile_button.tooltip_text = "Model profile"
	profile_button.fit_to_longest_item = false
	profile_button.clip_text = true
	profile_button.custom_minimum_size.x = Style.px(120)
	profile_button.item_selected.connect(_on_profile_selected)
	bar.add_child(profile_button)
	var gear := Style.icon_button(&"Tools", "Settings", "⚙")
	gear.pressed.connect(settings.open)
	bar.add_child(gear)

	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(scroll)
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_theme_constant_override(&"margin_right", Style.px(6))
	scroll.add_child(margin)
	transcript.add_theme_constant_override(&"separation", Style.px(8))
	margin.add_child(transcript)
	scroll.get_v_scroll_bar().changed.connect(_scroll_to_end)
	scroll.gui_input.connect(func(_e): _update_follow.call_deferred())
	scroll.get_v_scroll_bar().scrolling.connect(_update_follow)

	plan_header.flat = true
	plan_header.toggle_mode = true
	plan_header.button_pressed = true
	plan_header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	plan_header.clip_text = true
	plan_header.toggled.connect(func(on): plan_box.visible = on)
	column.add_child(plan_header)
	column.add_child(plan_box)
	plan_box.add_theme_constant_override(&"separation", 0)

	var status_row := HBoxContainer.new()
	column.add_child(status_row)
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	status_label.clip_text = true
	status_label.modulate.a = 0.8
	status_row.add_child(status_label)
	usage_label.modulate.a = 0.6
	usage_label.mouse_filter = Control.MOUSE_FILTER_PASS
	status_row.add_child(usage_label)

	column.add_child(attachments_box)
	input.placeholder_text = "Describe what to build or change…"
	input.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	input.scroll_fit_content_height = true
	input.custom_minimum_size.y = Style.px(64)
	input.tooltip_text = "Enter sends, Shift+Enter starts a new line. Drop files or nodes here to mention them, or paste an image."
	input.gui_input.connect(_on_input_event)
	input.set_drag_forwarding(Callable(), _can_drop, _drop)
	column.add_child(input)
	var actions := HBoxContainer.new()
	column.add_child(actions)
	for mode in SettingsDialog.MODES:
		mode_button.add_item({Config.MODE_ASK: "Ask first", Config.MODE_AUTO_EDIT: "Auto edit", Config.MODE_FULL_AUTO: "Full auto"}[mode[0]])
		mode_button.set_item_tooltip(mode_button.item_count - 1, mode[1])
	mode_button.tooltip_text = "What the agent may do without asking"
	mode_button.item_selected.connect(func(i):
		config.general.permission_mode = SettingsDialog.MODES[i][0]
		config.save())
	actions.add_child(mode_button)
	var gap := Control.new()
	gap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions.add_child(gap)
	stop_button.text = "Stop"
	stop_button.icon = Style.icon(&"Stop")
	stop_button.pressed.connect(agent.cancel)
	actions.add_child(stop_button)
	send_button.text = "Send"
	send_button.pressed.connect(submit)
	actions.add_child(send_button)
	stop_button.hide()


func _process(_delta: float) -> void:
	if agent.running and is_visible_in_tree():
		status_label.text = "%s %s" % [SPINNER[Time.get_ticks_msec() / 200 % SPINNER.size()], _status_text()]


# --- Actions ---

func submit() -> void:
	var text := input.text.strip_edges()
	if text == "" and _attachments.is_empty():
		return
	var problem := Config.validate_profile(config.active_profile())
	if problem != "":
		_add(Views.NoticeView.new(problem, true))
		settings.open()
		return
	var images := []
	var mentions := PackedStringArray()
	for attachment in _attachments:
		if attachment.has("image"):
			images.append(attachment.image)
		else:
			mentions.append(attachment.text)
	input.clear()
	_attachments.clear()
	_show_attachments()
	_follow = true
	agent.send(text, images, "Attached by the user:\n" + "\n".join(mentions) if not mentions.is_empty() else "")


func new_chat() -> void:
	if agent.running:
		_add(Views.NoticeView.new("Stop the agent before starting a new chat.", false))
		return
	agent.new_session()
	rebuild()
	input.grab_focus()


func _fill_history() -> void:
	var popup := history_menu.get_popup()
	popup.clear()
	for entry in agent.store.list_sessions().slice(0, 30) if agent.store else []:
		var when := Time.get_datetime_string_from_unix_time(int(entry.updated) + Time.get_time_zone_from_system().bias * 60, true).left(16)
		popup.add_item("%s   %s" % [when, entry.title if entry.title != "" else "(untitled)"])
		popup.set_item_metadata(-1, entry.id)
	if popup.item_count == 0:
		popup.add_item("No previous chats")
		popup.set_item_disabled(0, true)


func _on_history_selected(index: int) -> void:
	var id: Variant = history_menu.get_popup().get_item_metadata(index)
	if id is String and not agent.running and agent.open_session(id):
		rebuild()
	elif agent.running:
		_add(Views.NoticeView.new("Stop the agent before switching chats.", false))


func _on_profile_selected(index: int) -> void:
	config.general.active_profile = profile_button.get_item_metadata(index)
	config.save()


func _on_revert_requested(turn: String) -> void:
	if agent.running or agent.checkpoints == null:
		_add(Views.NoticeView.new("Stop the agent before reverting.", false))
		return
	_revert_turn = turn
	_revert_dialog.title = "Revert Changes"
	_revert_dialog.dialog_text = "Restore all project files to how they were before this message?\nEdits you made to the same files since then are lost too."
	_revert_dialog.popup_centered()


signal reverted(paths: PackedStringArray)


func _on_revert_confirmed() -> void:
	var paths := agent.revert_from(_revert_turn)
	_add(Views.NoticeView.new("Restored %d files:\n%s" % [paths.size(), "\n".join(paths)] if not paths.is_empty() else "There were no file changes to revert.", false))
	if not paths.is_empty():
		reverted.emit(paths)


# --- Transcript ---

func refresh_config() -> void:
	profile_button.clear()
	for profile in config.profiles:
		profile_button.add_item(profile.name)
		profile_button.set_item_metadata(-1, profile.id)
		profile_button.set_item_tooltip(profile_button.item_count - 1, "%s at %s" % [profile.model, profile.base_url])
		if profile.id == config.active_profile().id:
			profile_button.select(profile_button.item_count - 1)
	profile_button.visible = not config.profiles.is_empty()
	mode_button.select(maxi(0, SettingsDialog.MODES.map(func(m): return m[0]).find(config.general.permission_mode)))
	if _welcome:
		_show_welcome()


## Recreates the transcript from the session.
func rebuild() -> void:
	for child in transcript.get_children():
		transcript.remove_child(child)
		child.queue_free()
	_welcome = null
	_stream = null
	_tools.clear()
	_follow = true
	title_label.text = agent.session.title
	for message in agent.session.messages:
		_show_message(message)
	_show_plan(agent.session.plan)
	if agent.session.messages.is_empty():
		_show_welcome()


func _show_welcome() -> void:
	if _welcome:
		_welcome.queue_free()
	var column := VBoxContainer.new()
	column.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	column.add_theme_constant_override(&"separation", Style.px(8))
	_welcome = column
	transcript.add_child(column)
	var heading := Label.new()
	heading.text = "What should we build?"
	heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	heading.add_theme_font_size_override(&"font_size", Style.px(20))
	column.add_child(heading)
	if config.profiles.is_empty():
		var hint := Style.dim_label("Connect a language model first: a local server such as Ollama or LM Studio, or a hosted API.")
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		column.add_child(hint)
		var setup := Button.new()
		setup.text = "Set Up a Model"
		setup.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		setup.pressed.connect(settings.open)
		column.add_child(setup)
		return
	for example in EXAMPLES:
		var button := Button.new()
		button.text = example
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.pressed.connect(func():
			input.text = example
			input.grab_focus())
		column.add_child(button)


func _add(view: Control) -> void:
	if _welcome:
		transcript.remove_child(_welcome)
		_welcome.queue_free()
		_welcome = null
	transcript.add_child(view)


func _show_message(message: Dictionary) -> void:
	match message.role:
		"user":
			if message.get("kind", "") == "summary":
				var fold := Views.FoldView.new("Earlier conversation was summarized", Style.icon(&"Info"))
				fold.set_content_text(message.display)
				_add(fold)
			elif str(message.get("display", "")) != "" or not message.get("images", []).is_empty():
				var view := Views.UserView.new(message)
				view.revert_requested.connect(_on_revert_requested)
				_add(view)
		"assistant":
			var view := Views.AssistantView.new(message)
			view.link_clicked.connect(_open_link)
			if view.is_empty():
				view.free()
			else:
				_add(view)
			for call in message.get("tool_calls", []):
				if not agent.running:
					var parsed := Views.JsonUtil.parse_object_lenient(call.raw)
					_on_tool_started(call, parsed.value if parsed.ok else {})
		"tool":
			if not agent.running and _tools.has(message.tool_call_id):
				_tools[message.tool_call_id].finish(message)


func _on_message_added(message: Dictionary) -> void:
	title_label.text = agent.session.title
	if message.role == "assistant" and _stream:
		transcript.remove_child(_stream)
		_stream.queue_free()
		_stream = null
	_show_message(message)


func _on_stream_started() -> void:
	_discard_stream()
	_stream = Views.AssistantView.new()
	_stream.link_clicked.connect(_open_link)
	_add(_stream)


## Text of an interrupted reply stays visible; an empty placeholder does not.
func _discard_stream() -> void:
	if _stream and _stream.is_empty():
		transcript.remove_child(_stream)
		_stream.queue_free()
	_stream = null


func _on_tool_started(call: Dictionary, args: Dictionary) -> void:
	var view := Views.ToolView.new(call, args)
	_tools[call.id] = view
	_add(view)


func _on_tool_finished(call: Dictionary, result: Dictionary) -> void:
	if _tools.has(call.id):
		_tools[call.id].finish(result)


func _on_approval_requested(approval: Agent.Approval) -> void:
	_follow = true
	_add(Views.ApprovalView.new(approval))


func _on_running_changed(running: bool) -> void:
	stop_button.visible = running
	send_button.text = "Queue" if running else "Send"
	if not running:
		_discard_stream()
		_status = ""
		status_label.text = ""


func _set_status(text: String) -> void:
	_status = text
	_note_progress()


func _note_progress() -> void:
	_progress_at = Time.get_ticks_msec()


## Shows how long nothing has happened, so that a stalled server does not look like a
## broken agent.
func _status_text() -> String:
	var seconds := (Time.get_ticks_msec() - _progress_at) / 1000
	if seconds < 5 or agent.pending_approval:
		return _status
	if _status == "Thinking…":
		return "Waiting for the model… %d s" % seconds
	return "%s %d s" % [_status, seconds]


func _show_usage(usage: Dictionary, context: int) -> void:
	var window := int(config.active_profile().get("context_window", 0))
	usage_label.text = "%d%% context" % mini(100, context * 100 / window) if window > 0 and context > 0 else ""
	usage_label.tooltip_text = "Context: %d of %d tokens\nThis chat: %d in (%d cached), %d out" % [context, window, usage.input, usage.get("cached", 0), usage.output]


func _show_plan(plan: Array) -> void:
	for child in plan_box.get_children():
		plan_box.remove_child(child)
		child.queue_free()
	plan_header.visible = not plan.is_empty()
	plan_box.visible = not plan.is_empty() and plan_header.button_pressed
	var done := 0
	for step in plan:
		var label := Label.new()
		label.text = "   %s %s" % [{"done": "✓", "in_progress": "▸"}.get(step.status, "○"), step.step]
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.clip_text = true
		label.tooltip_text = step.step
		label.mouse_filter = Control.MOUSE_FILTER_PASS
		label.modulate.a = 0.55 if step.status == "done" else (1.0 if step.status == "in_progress" else 0.75)
		plan_box.add_child(label)
		if step.status == "done":
			done += 1
	plan_header.text = "Plan: %d of %d done" % [done, plan.size()]
	# A finished plan only takes up space.
	plan_header.button_pressed = done < plan.size() or plan.is_empty()


func _open_link(target: String) -> void:
	if target.begins_with("http://") or target.begins_with("https://"):
		OS.shell_open(target)
	elif target.begins_with("res://"):
		var line := -1
		var path := target
		var m := RegEx.create_from_string("^(.*\\.\\w+):(\\d+)$").search(target)
		if m:
			path = m.get_string(1)
			line = int(m.get_string(2))
		if not ResourceLoader.exists(path):
			return
		if path.get_extension() == "tscn":
			EditorInterface.open_scene_from_path(path)
		elif path.get_extension() == "gd":
			EditorInterface.set_main_screen_editor("Script")
			EditorInterface.edit_script(load(path), line)
		else:
			EditorInterface.select_file(path)


func _update_follow() -> void:
	var bar := scroll.get_v_scroll_bar()
	_follow = bar.value + bar.page >= bar.max_value - Style.px(40)


func _scroll_to_end() -> void:
	if _follow:
		scroll.scroll_vertical = int(scroll.get_v_scroll_bar().max_value)


# --- Input ---

func _on_input_event(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed:
		return
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.shift_pressed:
		# Accepting an IME composition must not send the message.
		if not input.has_ime_text():
			input.accept_event()
			submit()
	elif event.is_command_or_control_pressed() and event.keycode == KEY_V and DisplayServer.clipboard_has_image():
		input.accept_event()
		attach_image(DisplayServer.clipboard_get_image(), "Pasted image")
	elif event.keycode == KEY_ESCAPE and agent.running:
		input.accept_event()
		agent.cancel()


func attach_image(image: Image, label: String) -> void:
	if not config.active_profile().get("vision", false):
		_add(Views.NoticeView.new("This profile has no vision enabled. Turn on \"Model can see images\" in the settings if the model supports it.", false))
		return
	_attachments.append({"label": label, "image": preload("../tools/asset_tools.gd").encode_image(image)})
	_show_attachments()


func _can_drop(_at: Vector2, data: Variant) -> bool:
	return data is Dictionary and data.get("type") in ["files", "files_and_dirs", "nodes"]


func _drop(_at: Vector2, data: Variant) -> void:
	if data.type == "nodes":
		var root := EditorInterface.get_edited_scene_root()
		for path in data.nodes:
			var node := get_tree().root.get_node_or_null(path)
			if node and root:
				var relative := str(root.get_path_to(node))
				_attachments.append({"label": node.name, "text": "- node %s (%s) in %s" % [relative, node.get_class(), root.scene_file_path]})
	else:
		for path in data.files:
			_attachments.append({"label": path.get_file(), "text": "- file %s" % path})
	_show_attachments()


func _show_attachments() -> void:
	for child in attachments_box.get_children():
		attachments_box.remove_child(child)
		child.queue_free()
	for attachment in _attachments:
		var chip := Button.new()
		chip.text = attachment.label + "  ×"
		chip.tooltip_text = "Click to remove"
		chip.pressed.connect(func():
			_attachments.erase(attachment)
			_show_attachments())
		attachments_box.add_child(chip)
	attachments_box.visible = not _attachments.is_empty()
