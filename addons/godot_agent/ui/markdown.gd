@tool
extends RefCounted
## Converts the Markdown subset used in chat replies to BBCode.


## Splits text into blocks: {type: "text", bbcode} or {type: "code", language, text}.
## An unterminated fence (while streaming) still yields a code block.
static func parse(markdown: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var lines := markdown.replace("\r\n", "\n").split("\n")
	var text := PackedStringArray()
	var i := 0
	while i < lines.size():
		var stripped := lines[i].strip_edges()
		if stripped.begins_with("```") or stripped.begins_with("~~~"):
			_flush(text, out)
			var fence := stripped.left(3)
			var language := stripped.substr(3).strip_edges()
			var indent := lines[i].length() - lines[i].strip_edges(true, false).length()
			var code := PackedStringArray()
			i += 1
			while i < lines.size() and lines[i].strip_edges() != fence:
				code.append(lines[i].substr(mini(indent, lines[i].length() - lines[i].strip_edges(true, false).length())))
				i += 1
			out.append({"type": "code", "language": language, "text": "\n".join(code)})
		else:
			text.append(lines[i])
		i += 1
	_flush(text, out)
	return out


static func _flush(lines: PackedStringArray, out: Array[Dictionary]) -> void:
	if not "\n".join(lines).strip_edges().is_empty():
		out.append({"type": "text", "bbcode": to_bbcode("\n".join(lines).strip_edges(false, true).trim_prefix("\n"))})
	lines.clear()


static func to_bbcode(markdown: String) -> String:
	var out := PackedStringArray()
	var lines := markdown.split("\n")
	var bullet := RegEx.create_from_string("^(\\s*)[-*+]\\s+(\\[[ xX]\\]\\s+)?(.*)$")
	var numbered := RegEx.create_from_string("^(\\s*)(\\d+)[.)]\\s+(.*)$")
	var heading := RegEx.create_from_string("^(#{1,6})\\s+(.*?)\\s*#*$")
	var rule := RegEx.create_from_string("^\\s*([-*_])(\\s*\\1){2,}\\s*$")
	var i := 0
	while i < lines.size():
		var line := lines[i]
		if line.strip_edges().begins_with("|") and i + 1 < lines.size() and RegEx.create_from_string("^\\s*\\|?[\\s:|-]*-[\\s:|-]*$").search(lines[i + 1]):
			var rows := [_cells(line)]
			i += 2
			while i < lines.size() and lines[i].strip_edges().begins_with("|"):
				rows.append(_cells(lines[i]))
				i += 1
			out.append(_table(rows))
			continue
		var m := heading.search(line)
		if m:
			var size: int = [20, 18, 16, 15, 14, 14][m.get_string(1).length() - 1]
			out.append("[font_size={%d}][b]%s[/b][/font_size]" % [size, inline(m.get_string(2))])
		elif rule.search(line):
			out.append("[color=#80808080]────────────────[/color]")
		elif bullet.search(line):
			m = bullet.search(line)
			var mark := "•"
			if m.get_string(2) != "":
				mark = "☑" if m.get_string(2).to_lower().contains("x") else "☐"
			out.append("%s%s %s" % [_indent(m.get_string(1)), mark, inline(m.get_string(3))])
		elif numbered.search(line):
			m = numbered.search(line)
			out.append("%s%s. %s" % [_indent(m.get_string(1)), m.get_string(2), inline(m.get_string(3))])
		elif line.begins_with(">"):
			out.append("[color=#a0a0a0]┃ %s[/color]" % inline(line.trim_prefix(">").strip_edges()))
		else:
			out.append(inline(line))
		i += 1
	return "\n".join(out)


static func _indent(spaces: String) -> String:
	return "   ".repeat(1 + spaces.replace("\t", "  ").length() / 2)


static func _cells(line: String) -> PackedStringArray:
	var out := PackedStringArray()
	for cell in line.strip_edges().trim_prefix("|").trim_suffix("|").split("|"):
		out.append(cell.strip_edges())
	return out


static func _table(rows: Array) -> String:
	var columns: int = rows[0].size()
	var out := "[table=%d]" % columns
	for r in rows.size():
		for c in columns:
			var cell: String = inline(rows[r][c]) if c < rows[r].size() else ""
			out += "[cell padding=0,2,16,2]%s[/cell]" % ("[b]%s[/b]" % cell if r == 0 else cell)
	return out + "[/table]"


static func escape(text: String) -> String:
	return text.replace("[", "[lb]")


## Formats code spans, bold, italics, strikethrough and links.
static func inline(text: String) -> String:
	var out := ""
	var i := 0
	while i < text.length():
		if text[i] == "`":
			var end := text.find("`", i + 1)
			if end > i:
				var code := text.substr(i + 1, end - i - 1)
				var body := "[code]%s[/code]" % escape(code)
				# Project paths open in the editor when clicked.
				if RegEx.create_from_string("^res://[^\\s]+\\.\\w+(:\\d+)?$").search(code):
					body = "[url=%s]%s[/url]" % [code, body]
				out += body
				i = end + 1
				continue
		if text[i] == "\\" and i + 1 < text.length() and text[i + 1] in ["*", "_", "`", "[", "]", "\\", "#"]:
			out += escape(text[i + 1])
			i += 2
			continue
		var consumed := false
		for rule in [["***", "[b][i]%s[/i][/b]"], ["**", "[b]%s[/b]"], ["__", "[b]%s[/b]"], ["~~", "[s]%s[/s]"], ["*", "[i]%s[/i]"], ["_", "[i]%s[/i]"]]:
			var mark: String = rule[0]
			if text.substr(i, mark.length()) != mark:
				continue
			var start := i + mark.length()
			var close := text.find(mark, start)
			# snake_case and "2 * 3 * 4" are not emphasis.
			var word_before: bool = mark[0] == "_" and i > 0 and _is_word(text[i - 1])
			while close > 0 and mark[0] == "_" and close + mark.length() < text.length() and _is_word(text[close + mark.length()]):
				close = text.find(mark, close + 1)
			if word_before or close <= start or text[start] == " " or text[close - 1] == " ":
				continue
			out += rule[1].replace("%s", inline(text.substr(start, close - start)))
			i = close + mark.length()
			consumed = true
			break
		if consumed:
			continue
		if text[i] == "[":
			var m := RegEx.create_from_string("^\\[([^\\]]+)\\]\\(([^)\\s]+)\\)").search(text.substr(i))
			if m:
				out += "[url=%s]%s[/url]" % [m.get_string(2).replace("]", "%5D").replace("[", "%5B"), inline(m.get_string(1))]
				i += m.get_end()
				continue
		out += escape(text[i])
		i += 1
	return out


static func _is_word(c: String) -> bool:
	return c == "_" or c.to_lower() != c.to_upper() or c.is_valid_int()
