#!/usr/bin/env bash
# The plugin's gates, as CI runs them: `scripts/check.sh [analyze|test|workflow]`.
# No argument runs all three. Exits non-zero on any analyzer diagnostic, failed
# test or CI workflow rule (tests/check_workflow.py).
# luau-lsp comes from $LUAU_LSP or PATH; luau from PATH.
set -euo pipefail

cd "$(dirname "$0")/.."

analyze() {
	local out
	# luau-lsp exits 0 on lint warnings, so a diagnostic line ("file(12,3): ...")
	# fails the gate too; its [INFO]/[WARN] log lines do not.
	if ! out=$("${LUAU_LSP:-luau-lsp}" analyze --platform=standard --definitions=@tern=tern.d.luau host.luau window.luau lib/*.luau 2>&1); then
		printf '%s\n' "$out"
		echo "analyze: luau-lsp failed" >&2
		return 1
	fi
	printf '%s\n' "$out"
	# No `grep -q` and no printf pipe: under pipefail an early exit would SIGPIPE
	# the writer and turn a match into "no diagnostics" on large output.
	if grep -v -E '^\[(INFO|WARN)\]' <<<"$out" | grep -E '\([0-9]+,[0-9]+\): ' >/dev/null; then
		echo "analyze: diagnostics found" >&2
		return 1
	fi
}

run_tests() {
	local bundle="${TMPDIR:-/tmp}/qf-tests.luau"
	python3 tests/bundle.py "$bundle"
	luau "$bundle"
}

workflow() {
	python3 tests/check_workflow.py
}

case "${1:-all}" in
analyze) analyze ;;
test) run_tests ;;
workflow) workflow ;;
all)
	analyze
	run_tests
	workflow
	;;
*)
	echo "usage: scripts/check.sh [analyze|test|workflow]" >&2
	exit 2
	;;
esac
