@tool
extends RefCounted
## Line diff for approval previews.

const CONTEXT := 3
const MAX_CELLS := 4000000


## Returns [{kind: "same"|"add"|"remove"|"skip", text}] with unchanged regions folded.
static func lines(old: String, new: String) -> Array[Dictionary]:
	var a := old.replace("\r\n", "\n").split("\n") if old != "" else PackedStringArray()
	var b := new.replace("\r\n", "\n").split("\n") if new != "" else PackedStringArray()
	var head := 0
	while head < a.size() and head < b.size() and a[head] == b[head]:
		head += 1
	var tail := 0
	while tail < a.size() - head and tail < b.size() - head and a[-1 - tail] == b[-1 - tail]:
		tail += 1
	var full: Array[Dictionary] = []
	for i in head:
		full.append({"kind": "same", "text": a[i]})
	full.append_array(_middle(a.slice(head, a.size() - tail), b.slice(head, b.size() - tail)))
	for i in range(a.size() - tail, a.size()):
		full.append({"kind": "same", "text": a[i]})
	return _fold(full)


static func _middle(a: PackedStringArray, b: PackedStringArray) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var n := a.size()
	var m := b.size()
	if n * m > MAX_CELLS or n == 0 or m == 0:
		for line in a:
			out.append({"kind": "remove", "text": line})
		for line in b:
			out.append({"kind": "add", "text": line})
		return out
	# Longest common subsequence, computed from the end so it can be read forwards.
	var width := m + 1
	var table := PackedInt32Array()
	table.resize((n + 1) * width)
	for i in range(n - 1, -1, -1):
		for j in range(m - 1, -1, -1):
			table[i * width + j] = table[(i + 1) * width + j + 1] + 1 if a[i] == b[j] else maxi(table[(i + 1) * width + j], table[i * width + j + 1])
	var x := 0
	var y := 0
	while x < n or y < m:
		if x < n and y < m and a[x] == b[y]:
			out.append({"kind": "same", "text": a[x]})
			x += 1
			y += 1
		elif y >= m or x < n and table[(x + 1) * width + y] >= table[x * width + y + 1]:
			out.append({"kind": "remove", "text": a[x]})
			x += 1
		else:
			out.append({"kind": "add", "text": b[y]})
			y += 1
	return out


static func _fold(full: Array[Dictionary]) -> Array[Dictionary]:
	var keep := PackedByteArray()
	keep.resize(full.size())
	for i in full.size():
		if full[i].kind != "same":
			for j in range(maxi(0, i - CONTEXT), mini(full.size(), i + CONTEXT + 1)):
				keep[j] = 1
	var out: Array[Dictionary] = []
	var skipped := 0
	for i in full.size():
		if keep[i]:
			if skipped > 0:
				out.append({"kind": "skip", "text": "%d unchanged lines" % skipped})
				skipped = 0
			out.append(full[i])
		else:
			skipped += 1
	if skipped > 0:
		out.append({"kind": "skip", "text": "%d unchanged lines" % skipped})
	return out


static func to_bbcode(entries: Array[Dictionary], limit := 400) -> String:
	var out := PackedStringArray()
	for entry in entries.slice(0, limit):
		var text: String = entry.text.replace("[", "[lb]")
		match entry.kind:
			"add": out.append("[color=#73d08a]+ %s[/color]" % text)
			"remove": out.append("[color=#f2777a]- %s[/color]" % text)
			"skip": out.append("[color=#808080]  ⋯ %s[/color]" % text)
			_: out.append("  " + text)
	if entries.size() > limit:
		out.append("[color=#808080]  ⋯ %d more lines[/color]" % (entries.size() - limit))
	return "\n".join(out)
