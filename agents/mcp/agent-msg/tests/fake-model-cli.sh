#!/usr/bin/env bash
# fake-model-cli.sh <folder>: writes stand-ins for the claude and codex programs into the folder,
# for the tests of models (#1079). Put the folder first in PATH. They answer only what models.mjs
# asks, in the formats of Claude Code 2.1.352 and Codex CLI 0.177.4: --version, --help, and
# "codex debug models". The members themselves are started by the fake agents of the tests.
#   FAKE_CLAUDE_OLD=1       another, older Claude, whose --help has no --effort
#   FAKE_CODEX_MODELS=FILE  what "codex debug models" prints instead of the list made here
#   FAKE_CODEX_FAIL=1       "codex debug models" fails
set -euo pipefail
dir=$1
mkdir -p "$dir"

levels() { local out="" level; for level in "$@"; do out+="${out:+,}{\"effort\":\"${level}\",\"description\":\"x\"}"; done; echo "[$out]"; }
model() { printf '{"slug":"%s","display_name":"%s","default_reasoning_level":"%s","supported_reasoning_levels":%s,"visibility":"%s","priority":%s}' "$@"; }
printf '{"models":[%s,%s,%s,%s]}\n' \
  "$(model gpt-6.3-astra GPT-6.3-Astra medium "$(levels low medium high xhigh max)" list 1)" \
  "$(model gpt-6.2-astra GPT-6.2-Astra medium "$(levels low medium high xhigh)" list 2)" \
  "$(model gpt-6.2-sol GPT-6.2-Sol medium "$(levels low medium high)" list 3)" \
  "$(model gpt-6-luna GPT-6-Luna medium "$(levels low medium)" list 8)" >"${dir}/codex-models.json"

cat >"${dir}/claude" <<'SH'
#!/bin/sh
case "$1" in
  --version) if [ -n "$FAKE_CLAUDE_OLD" ]; then echo "1.0.1 (Claude Code)"; else echo "2.1.352 (Claude Code)"; fi ;;
  --help)
    echo "Usage: claude [options] [command] [prompt]"
    [ -n "$FAKE_CLAUDE_OLD" ] || echo "  --effort <level>                      Effort level for the current session"
    echo "  --model <model>                       Model for the current session." ;;
  *) echo "the fake claude of the tests only answers --version and --help: $*" >&2; exit 2 ;;
esac
SH
cat >"${dir}/codex" <<'SH'
#!/bin/sh
case "$1 $2" in
  "--version "*) echo "codex-cli 0.177.4" ;;
  "--help "*) printf '%s\n' "Usage: codex [OPTIONS] [PROMPT]" "  -c, --config <key=value>" "  -m, --model <MODEL>" ;;
  "debug models") [ -z "$FAKE_CODEX_FAIL" ] || exit 1; cat "${FAKE_CODEX_MODELS:-$(dirname "$0")/codex-models.json}" ;;
  *) echo "the fake codex of the tests only answers --version, --help and debug models: $*" >&2; exit 2 ;;
esac
SH
chmod +x "${dir}/claude" "${dir}/codex"
