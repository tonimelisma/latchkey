#!/bin/bash
# The CAPTCHA evals (spec 018 FR-1820, FR-1822): each real model Claude can hand a CAPTCHA
# to clicks Yes on an "Are you a human?" page and solves both made-up CAPTCHA pages, in Claude's
# page, and Claude goes on there. Started by hand only: every run costs money on the API keys it
# uses.
#
#   make -C macos browser-task-evals                            every model
#   make -C macos browser-task-evals ARGS="gpt-6-luna glm-5.4"  some models
#
# The keys come from the environment (LATCHKEY_EVAL_OPENAI_KEY and so on), else from the Azure Key
# Vault that LATCHKEY_KEYVAULT_DEV names, read with `az login`. No key is printed or written down.
set -euo pipefail
cd "$(dirname "$0")/.."

models=all
[ $# -eq 0 ] || models=$(IFS=,; echo "$*")

pids=()
names=()
dir=$(mktemp -d)
# A fetch whose key was never read would wait on its pipe for ever.
cleanup() {
	for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2>/dev/null || true; done
	rm -rf "$dir"
}
trap cleanup EXIT
run() {
	xcodebuild -project Latchkey.xcodeproj -scheme Latchkey -destination 'platform=macOS' \
		-derivedDataPath build/DerivedData -only-testing:LatchkeyTests/BrowserTaskEvals "$@"
}
# Built before any key is read, so none can reach a build log.
run build-for-testing >"$dir/build.log" 2>&1 || {
	grep 'error:' "$dir/build.log" >&2
	exit 1
}
while read -r provider secret ids; do
	# Only the chosen models' companies.
	wanted=
	for m in "${@:-$ids}"; do [[ $m != $ids* ]] || wanted=1; done
	[ -n "$wanted" ] || continue
	name=LATCHKEY_EVAL_${provider}_KEY
	names+=("$name")
	if [ -n "${!name:-}" ]; then
		continue
	fi
	: "${LATCHKEY_KEYVAULT_DEV:?set it to the vault with the API keys, or set $name}"
	mkfifo -m 600 "$dir/$name"
	az keyvault secret show --vault-name "$LATCHKEY_KEYVAULT_DEV" --name "$secret" --query value -o tsv >"$dir/$name" </dev/null &
	pids+=($!)
done <<'KEYS'
OPENAI openai-api-key gpt
ANTHROPIC anthropic-api-key claude
GEMINI gemini-api-key gemini
DEEPSEEK deepseek-api-key deepseek
MINIMAX minimax-api-key MiniMax
KIMI moonshot-api-key kimi
QWEN alibaba-api-key qwen
GLM zai-api-key glm
KEYS
[ ${#names[@]} -gt 0 ] || {
	echo "browser-task-evals: no such model: $*" >&2
	exit 1
}
for name in "${names[@]}"; do
	value=${!name:-}
	[ ! -p "$dir/$name" ] || value=$(cat "$dir/$name")
	[ -n "$value" ] || {
		echo "browser-task-evals: no $name" >&2
		exit 1
	}
	# xcodebuild gives the tests what starts with TEST_RUNNER_, without that beginning.
	export "TEST_RUNNER_$name=$value"
done
for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid"; done

status=0
TEST_RUNNER_LATCHKEY_BROWSER_TASK_EVALS=$models run test-without-building -resultBundlePath "$dir/evals.xcresult" \
	>"$dir/evals.log" 2>&1 || status=$?
[ -d "$dir/evals.xcresult" ] || {
	tail -20 "$dir/evals.log" >&2
	exit 1
}
# One line a model, and under it what went wrong.
xcrun xcresulttool get test-results tests --path "$dir/evals.xcresult" |
	jq -r '.. | objects | select(.nodeType? == "Arguments") | "\(.result)  \(.name)", (.children[]? | "        \(.name)")'
exit $status
