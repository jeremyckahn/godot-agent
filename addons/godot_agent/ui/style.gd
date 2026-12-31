@tool
extends RefCounted
## Shared look, derived from the editor theme so that it follows light and dark themes.


static func scale() -> float:
	return EditorInterface.get_editor_scale() if Engine.is_editor_hint() else 1.0


static func px(value: float) -> int:
	return roundi(value * scale())


static func color(name: StringName, fallback := Color.GRAY) -> Color:
	if Engine.is_editor_hint():
		var theme := EditorInterface.get_editor_theme()
		if theme.has_color(name, &"Editor"):
			return theme.get_color(name, &"Editor")
	return fallback


static func icon(name: StringName) -> Texture2D:
	if Engine.is_editor_hint():
		var theme := EditorInterface.get_editor_theme()
		if theme.has_icon(name, &"EditorIcons"):
			return theme.get_icon(name, &"EditorIcons")
	return null


static func box(background: Color, border := Color.TRANSPARENT, padding := 8.0, radius := 6.0) -> StyleBoxFlat:
	var out := StyleBoxFlat.new()
	out.bg_color = background
	out.set_corner_radius_all(px(radius))
	out.set_content_margin_all(px(padding))
	if border.a > 0.0:
		out.border_color = border
		out.set_border_width_all(maxi(1, px(1)))
	return out


static func tint(alpha: float) -> Color:
	var base := color(&"mono_color", Color.WHITE)
	return Color(base, alpha)


static func icon_button(icon_name: StringName, tooltip: String, fallback := "") -> Button:
	var out := Button.new()
	out.flat = true
	out.icon = icon(icon_name)
	if out.icon == null:
		out.text = fallback
	out.tooltip_text = tooltip
	out.accessibility_name = tooltip
	out.focus_mode = Control.FOCUS_ALL
	return out


static func dim_label(text: String) -> Label:
	var out := Label.new()
	out.text = text
	out.modulate.a = 0.65
	return out


static func rich_text(bbcode := "") -> RichTextLabel:
	var out := RichTextLabel.new()
	out.bbcode_enabled = true
	out.fit_content = true
	out.selection_enabled = true
	out.context_menu_enabled = true
	out.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	out.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	out.scroll_active = false
	out.text = scaled(bbcode)
	return out


## Applies the editor scale to `font_size={n}` placeholders.
static func scaled(bbcode: String) -> String:
	var out := bbcode
	for size in [20, 18, 16, 15, 14]:
		out = out.replace("{%d}" % size, str(px(size)))
	return out


static func code_font() -> Font:
	if Engine.is_editor_hint():
		return EditorInterface.get_editor_theme().get_font(&"source", &"EditorFonts")
	return null


## Read-only code in a horizontally scrolling box of limited height.
static func code_block(text: String, bbcode := "", max_lines := 24) -> Control:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override(&"panel", box(color(&"dark_color_2", Color(0.1, 0.1, 0.1)), tint(0.08), 6))
	var label := rich_text()
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.add_theme_font_size_override(&"normal_font_size", px(12))
	if code_font():
		label.add_theme_font_override(&"normal_font", code_font())
	if bbcode != "":
		label.text = bbcode
	else:
		label.bbcode_enabled = false
		label.text = text
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var count := (bbcode if bbcode != "" else text).count("\n") + 1
	scroll.custom_minimum_size.y = px(17) * mini(count, max_lines) + px(8)
	scroll.add_child(label)
	panel.add_child(scroll)
	return panel
