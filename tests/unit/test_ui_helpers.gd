extends "../support/test_case.gd"

const Markdown := preload("res://addons/godot_agent/ui/markdown.gd")
const Diff := preload("res://addons/godot_agent/ui/diff.gd")


func test_inline_markdown() -> void:
	for pair in [
		["**bold** and *it*", "[b]bold[/b] and [i]it[/i]"],
		["snake_case_name and 2 * 3 * 4", "snake_case_name and 2 * 3 * 4"],
		["_em_ __strong__ ~~no~~", "[i]em[/i] [b]strong[/b] [s]no[/s]"],
		["`a[0] ** b`", "[code]a[lb]0] ** b[/code]"],
		["array[1]", "array[lb]1]"],
		["[docs](https://x.y)", "[url=https://x.y]docs[/url]"],
		["`res://a/b.gd:12`", "[url=res://a/b.gd:12][code]res://a/b.gd:12[/code][/url]"],
		["unclosed **bold", "unclosed **bold"],
		["\\*literal\\*", "*literal*"],
		["***both***", "[b][i]both[/i][/b]"],
	]:
		eq(Markdown.inline(pair[0]), pair[1])


func test_model_output_cannot_inject_bbcode() -> void:
	lacks(Markdown.inline("[img]res://x.png[/img] [url=file:///etc]x[/url]"), "[img]")
	lacks(Markdown.inline("[a[b]](x[/url][img]y[/img])"), "[img]")


func test_blocks() -> void:
	var blocks := Markdown.parse("# Title\ntext\n```gdscript\nvar a = [1]\n```\n- item\n  1. sub\n- [x] done")
	eq(blocks.map(func(b): return b.type), ["text", "code", "text"])
	eq([blocks[1].language, blocks[1].text], ["gdscript", "var a = [1]"])
	contains(blocks[0].bbcode, "[b]Title[/b]")
	contains(blocks[2].bbcode, "• item")
	contains(blocks[2].bbcode, "☑ done")
	eq(Markdown.parse("```\nstreaming").size(), 1)
	eq(Markdown.parse("  \n "), [] as Array[Dictionary])


func test_table() -> void:
	var out := Markdown.to_bbcode("| a | b |\n|---|:-:|\n| 1 | 2 |\nafter")
	contains(out, "[table=2]")
	eq(out.count("[cell"), 4)
	contains(out, "after")


func test_diff() -> void:
	var kinds := func(entries): return entries.map(func(e): return e.kind[0] + e.text)
	eq(kinds.call(Diff.lines("a\nb\nc", "a\nX\nc")), ["sa", "rb", "aX", "sc"])
	eq(kinds.call(Diff.lines("", "new\nfile")), ["anew", "afile"])
	eq(kinds.call(Diff.lines("a\nb", "")), ["ra", "rb"])
	var long := "\n".join(range(50).map(str))
	var folded := Diff.lines(long, long.replace("\n25\n", "\nX\n"))
	eq(folded.size(), 10)
	eq([folded[0].kind, folded[0].text], ["skip", "22 unchanged lines"])
	contains(Diff.to_bbcode(folded), "+ X")
