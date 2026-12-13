#!/usr/bin/env bash
# Check the syntax of every shell and JavaScript file in this repository, and run ShellCheck
# if it is installed. Only errors of ShellCheck fail; its warnings are counted.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

failed=0
checked=0
shell_files=()
check() {
  local file=$1
  shift
  checked=$((checked + 1))
  "$@" "$file" || { echo "syntax error: $file" >&2; failed=1; }
}

# New files that are not committed yet count too.
while IFS= read -r file; do
  [[ -f "$file" && ! -L "$file" ]] || continue
  case "$file" in
    *.mjs) check "$file" node --check ;;
    *.zsh | zsh/.*) check "$file" zsh -n ;;
    *)
      IFS= read -r first <"$file" || true
      case "$first" in
        '#!'*zsh*) check "$file" zsh -n ;;
        '#!'*bash*) check "$file" /bin/bash -n; shell_files+=("$file") ;;
        '#!'*sh*) check "$file" sh -n; shell_files+=("$file") ;;
        *) [[ "$file" != *.sh ]] || { echo "no #! line: $file" >&2; failed=1; } ;;
      esac
      ;;
  esac
done < <(git ls-files --cached --others --exclude-standard)

if command -v shellcheck >/dev/null; then
  shellcheck -S error "${shell_files[@]}" || failed=1
  warnings="$(shellcheck -S warning -f gcc "${shell_files[@]}" || true)"
  echo "ShellCheck: $(grep -c ' warning: ' <<<"$warnings" || true) warning(s)"
  [[ "${1:-}" != --warnings ]] || grep ' warning: ' <<<"$warnings" || true
else
  echo "ShellCheck is not installed; skipped."
fi
((failed == 0)) || exit 1
echo "syntax of $checked files is correct"
