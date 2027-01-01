#!/usr/bin/env bash
# Runs all tests. Usage: [GODOT=/path/to/godot] [TEST_FILTER=text] tests/run.sh [unit|editor]
#
# unit    core logic, without the editor
# editor  the real tools in a real (headless) editor with a throwaway project
set -u
cd "$(dirname "$0")/.."
GODOT="${GODOT:-godot}"
suite="${1:-all}"
status=0

run_unit() {
	"$GODOT" --headless --path . -s tests/run_unit.gd || status=1
}

# Each test file gets its own project and editor, all at the same time.
run_editor_file() {
	local file="$1" work="$2"
	mkdir -p "$work/project/addons" "$work/project/tests/editor" "$work/home"
	cp -r addons/godot_agent "$work/project/addons/"
	cp -r tests/editor_plugin "$work/project/addons/agent_tests"
	cp -r tests/support "$work/project/tests/"
	cp "$file" "$work/project/tests/editor/"
	printf 'config_version=5\n[application]\nconfig/name="Agent Test %s"\n[rendering]\nrenderer/rendering_method="gl_compatibility"\n[editor_plugins]\nenabled=PackedStringArray("res://addons/godot_agent/plugin.cfg", "res://addons/agent_tests/plugin.cfg")\n' "$(basename "$work")" > "$work/project/project.godot"
	export GODOT_AGENT_HOME="$work/home"
	# The first start only imports, so that the tests begin with a settled project.
	timeout 120 "$GODOT" --headless --path "$work/project" --import > "$work/import.log" 2>&1
	# shellcheck disable=SC2086
	AGENT_RUN_TESTS=editor timeout "${TEST_TIMEOUT:-300}" "$GODOT" ${EDITOR_ARGS:---headless} --editor --path "$work/project" > "$work/log.txt" 2>&1
}

run_editor() {
	local root file name
	local files=()
	for file in tests/editor/test_*.gd; do
		# Do not start editors for files that the filter excludes.
		if grep -o '^func test_[a-z0-9_]*' "$file" | sed "s|^func |$(basename "$file")::|" | grep -qF -- "${TEST_FILTER:-}"; then
			files+=("$file")
		fi
	done
	if [ ${#files[@]} -eq 0 ]; then echo "No editor tests match '$TEST_FILTER'."; return; fi
	root="$(mktemp -d)"
	for file in "${files[@]}"; do
		while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-$(nproc)}" ]; do wait -n; done
		run_editor_file "$file" "$root/$(basename "$file" .gd)-$$" &
	done
	wait
	for file in "${files[@]}"; do
		name="$(basename "$file" .gd)"
		echo "== $name"
		if grep -q '^AGENT_TESTS_EXIT=0' "$root/$name-$$/log.txt"; then
			grep -E '^(ok|FAIL|[0-9]+ tests)' "$root/$name-$$/log.txt"
		else
			cat "$root/$name-$$/log.txt"
			echo "FAILED: $name"
			status=1
		fi
	done
	if [ -n "${KEEP_WORK:-}" ]; then echo "Kept $root"; else rm -rf "$root"; fi
}

[ "$suite" = editor ] || run_unit
[ "$suite" = unit ] || run_editor
exit $status
