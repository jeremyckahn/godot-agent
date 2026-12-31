@tool
extends RefCounted
## Builders for the entries of the chat transcript.

const Style := preload("style.gd")
const Markdown := preload("markdown.gd")
const Diff := preload("diff.gd")
const JsonUtil := preload("../core/json_util.gd")
const Agent := preload("../core/agent.gd")


class Images:
	static func view(image: Dictionary) -> Control:
		var decoded := Image.new()
		var bytes := Marshalls.base64_to_raw(str(image.get("data", "")))
		var err := decoded.load_jpg_from_buffer(bytes) if image.get("mime") == "image/jpeg" else decoded.load_png_from_buffer(bytes)
		if err != OK or decoded.is_empty():
			return null
		var rect := TextureRect.new()
		rect.texture = ImageTexture.create_from_image(decoded)
		rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
		# Pixel art should stay crisp when enlarged.
		if decoded.get_width() < 200:
			rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		var limit := Style.px(clampf(decoded.get_height(), 64, 200))
		var ratio := float(decoded.get_height()) / decoded.get_width()
		rect.custom_minimum_size.y = limit
		rect.resized.connect(func(): rect.custom_minimum_size.y = minf(limit, rect.size.x * ratio))
		rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		return rect


## A user message. Emits [signal revert_requested] with its turn id.
class UserView extends PanelContainer:
	signal revert_requested(turn: String)

	func _init(message: Dictionary) -> void:
		add_theme_stylebox_override(&"panel", Style.box(Color(Style.color(&"accent_color", Color.CORNFLOWER_BLUE), 0.16)))
		var column := VBoxContainer.new()
		add_child(column)
		var row := HBoxContainer.new()
		column.add_child(row)
		var label := Style.rich_text(Markdown.escape(str(message.get("display", message.content))))
		row.add_child(label)
		if message.has("turn"):
			var button := Style.icon_button(&"UndoRedo", "Revert file changes made since this message", "↶")
			button.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
			button.modulate.a = 0.7
			button.pressed.connect(func(): revert_requested.emit(message.turn))
			row.add_child(button)
		for image in message.get("images", []):
			var view := Images.view(image)
			if view:
				column.add_child(view)


## An assistant message, either complete or being streamed.
class AssistantView extends VBoxContainer:
	signal link_clicked(target: String)
	var _text := ""
	var _reasoning := ""
	var _body := VBoxContainer.new()
	var _thinking: FoldView
	var _dirty := false
	var _last_render := 0

	func _init(message := {}) -> void:
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_body.add_theme_constant_override(&"separation", Style.px(6))
		add_child(_body)
		_text = str(message.get("content", ""))
		_reasoning = str(message.get("reasoning", ""))
		_render()

	func add_text(value: String) -> void:
		_text += value
		_dirty = true

	func add_reasoning(value: String) -> void:
		_reasoning += value
		_dirty = true

	func is_empty() -> bool:
		return _text.strip_edges() == "" and _reasoning.strip_edges() == ""

	func _process(_delta: float) -> void:
		# Re-rendering for each token would be quadratic, so batch the updates.
		if _dirty and Time.get_ticks_msec() - _last_render > 80 + _text.length() / 100:
			_render()

	func _render() -> void:
		_dirty = false
		_last_render = Time.get_ticks_msec()
		if _reasoning.strip_edges() != "":
			if _thinking == null:
				_thinking = FoldView.new("Reasoning", null)
				add_child(_thinking)
				move_child(_thinking, 0)
			_thinking.set_content_text(_reasoning.strip_edges())
		var blocks := Markdown.parse(_text)
		for i in blocks.size():
			var block := blocks[i]
			var existing: Control = _body.get_child(i) if i < _body.get_child_count() else null
			if existing and existing.get_meta(&"block", {}) == block:
				continue
			# While streaming only the last block changes, usually by growing.
			if existing is RichTextLabel and block.type == "text":
				existing.text = Style.scaled(block.bbcode)
				existing.set_meta(&"block", block)
				continue
			var view: Control
			if block.type == "text":
				view = Style.rich_text(block.bbcode)
				view.meta_clicked.connect(func(meta): link_clicked.emit(str(meta)))
			else:
				view = _code_view(block)
			view.set_meta(&"block", block)
			_body.add_child(view)
			if existing:
				_body.move_child(view, i)
				_body.remove_child(existing)
				existing.queue_free()
		while _body.get_child_count() > blocks.size():
			var extra := _body.get_child(-1)
			_body.remove_child(extra)
			extra.queue_free()

	func _code_view(block: Dictionary) -> Control:
		var column := VBoxContainer.new()
		column.add_theme_constant_override(&"separation", 0)
		var header := HBoxContainer.new()
		var language := Style.dim_label(block.language if block.language != "" else "code")
		language.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		header.add_child(language)
		var copy := Style.icon_button(&"ActionCopy", "Copy code", "Copy")
		copy.pressed.connect(func(): DisplayServer.clipboard_set(block.text))
		header.add_child(copy)
		column.add_child(header)
		column.add_child(Style.code_block(block.text))
		return column


## A one-line header that expands to show details.
class FoldView extends VBoxContainer:
	var header := Button.new()
	var _content: Control
	var _pending := ""

	func _init(title: String, icon: Texture2D) -> void:
		add_theme_constant_override(&"separation", Style.px(2))
		header.text = title
		header.icon = icon
		header.flat = true
		header.toggle_mode = true
		header.alignment = HORIZONTAL_ALIGNMENT_LEFT
		header.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		header.clip_text = true
		header.modulate.a = 0.8
		header.tooltip_text = "Show details"
		header.toggled.connect(func(_on): _refresh())
		add_child(header)

	func set_content_text(text: String) -> void:
		_pending = text
		_refresh()

	## Content is only built when visible; long transcripts stay cheap.
	func _refresh() -> void:
		if _content:
			_content.queue_free()
			_content = null
		if header.button_pressed and _pending != "":
			_content = Style.code_block(_wrapped(_pending.left(20000)))
			add_child(_content)

	static func _wrapped(text: String) -> String:
		var out := PackedStringArray()
		for line in text.split("\n"):
			while line.length() > 160:
				out.append(line.left(160))
				line = line.substr(160)
			out.append(line)
		return "\n".join(out)


## A tool call with its outcome.
class ToolView extends PanelContainer:
	var fold: FoldView
	var _call: Dictionary
	var _column := VBoxContainer.new()

	func _init(call: Dictionary, args: Dictionary) -> void:
		_call = call
		add_theme_stylebox_override(&"panel", Style.box(Style.tint(0.05), Color.TRANSPARENT, 3))
		fold = FoldView.new(describe(call.name, args), Style.icon(&"Progress1"))
		fold.set_content_text(call.raw)
		_column.add_child(fold)
		add_child(_column)

	func finish(result: Dictionary) -> void:
		var failed: bool = result.get("is_error", false)
		fold.header.icon = Style.icon(&"StatusError" if failed else &"StatusSuccess")
		if fold.header.icon == null:
			fold.header.text = ("✗ " if failed else "✓ ") + fold.header.text
		var pretty := JsonUtil.parse_object_lenient(_call.raw)
		var request: String = JsonUtil.stringify(pretty.value, "  ") if pretty.ok else _call.raw
		fold.set_content_text(request.replace("\\n", "\n").replace("\\t", "\t") + "\n\n→ " + str(result.content))
		for image in result.get("images", []):
			var view := Images.view(image)
			if view:
				_column.add_child(view)

	static func describe(name: String, args: Dictionary) -> String:
		var parts := PackedStringArray()
		for key in ["path", "from", "scene", "parent", "node", "type", "class", "name", "query", "program", "signal", "url", "preset"]:
			if args.get(key) is String and args[key] != "":
				parts.append(args[key].left(80))
			if parts.size() == 2:
				break
		if name == "set_project_settings" and args.get("settings") is Dictionary:
			parts.append(", ".join(args.settings.keys()))
		return "%s  %s" % [name.capitalize(), "  ·  ".join(parts)]


## Asks the user to approve a tool call.
class ApprovalView extends PanelContainer:
	var approval: Agent.Approval
	var _buttons := HFlowContainer.new()
	var allow := Button.new()
	var always := Button.new()
	var deny := Button.new()
	var feedback := LineEdit.new()

	func _init(p_approval: Agent.Approval) -> void:
		approval = p_approval
		var warning := Style.color(&"warning_color", Color.ORANGE)
		add_theme_stylebox_override(&"panel", Style.box(Color(warning, 0.08), Color(warning, 0.6)))
		var column := VBoxContainer.new()
		add_child(column)
		var title := Label.new()
		title.text = "Allow %s?" % approval.call.name.capitalize()
		title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		column.add_child(title)
		var preview := approval.preview
		if preview.has("title"):
			var subtitle := Style.dim_label(preview.title)
			subtitle.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
			column.add_child(subtitle)
		if preview.has("diff"):
			column.add_child(Style.code_block("", Diff.to_bbcode(Diff.lines(preview.diff.old, preview.diff.new)), 18))
		elif preview.has("code"):
			column.add_child(Style.code_block(preview.code, "", 18))
		elif not approval.args.is_empty():
			column.add_child(Style.code_block(JsonUtil.stringify(approval.args, "  "), "", 12))
		feedback.placeholder_text = "Optional: tell the agent what to do instead"
		feedback.text_submitted.connect(func(_t): _resolve("deny"))
		column.add_child(feedback)
		column.add_child(_buttons)
		allow.text = "Allow"
		allow.pressed.connect(_resolve.bind("allow"))
		always.text = "Always Allow This Tool"
		always.tooltip_text = "Never ask again for %s. You can undo this in the settings." % approval.call.name
		always.pressed.connect(_resolve.bind("always"))
		deny.text = "Deny"
		deny.pressed.connect(_resolve.bind("deny"))
		for button in [allow, always, deny]:
			_buttons.add_child(button)
		# Also closes the card when the agent is stopped.
		approval.resolved.connect(queue_free)

	func _resolve(decision: String) -> void:
		approval.resolve(decision, feedback.text.strip_edges())


class NoticeView extends PanelContainer:
	func _init(text: String, is_error: bool) -> void:
		var accent := Style.color(&"error_color", Color.INDIAN_RED) if is_error else Style.tint(0.3)
		add_theme_stylebox_override(&"panel", Style.box(Color(accent, 0.1), Color(accent, 0.4), 6))
		var label := Style.rich_text(Markdown.escape(text))
		if not is_error:
			label.modulate.a = 0.75
		add_child(label)
