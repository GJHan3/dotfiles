#!/usr/bin/env bash
# Check the syntax of every shell and JavaScript file in this repository, and run ShellCheck
# if it is installed. Only errors of ShellCheck fail; its warnings are counted.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

failed=0
checked=0
shell_files=()
bash_files=() # *.bash without a #! line, for the check of names below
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
        *)
          [[ "$file" != *.sh ]] || { echo "no #! line: $file" >&2; failed=1; }
          [[ "$file" != *.bash ]] || bash_files+=("$file")
          ;;
      esac
      ;;
  esac
done < <(git ls-files --cached --others --exclude-standard)

# The bash 3.2 of macOS takes the bytes of a non-ASCII character right after $name, such as the
# first byte (0xEF) of "）", as part of the name: "#$asked）" reads the variable "asked\xEF", which
# set -u stops at as unbound. Write ${name} there. Comment lines are skipped.
glued="$(perl -ne 'print "$ARGV:$.: $_" if !/^\s*#/ && /(?<!\\)\$[A-Za-z_][A-Za-z0-9_]*[\x80-\xff]/; close ARGV if eof' \
  ${shell_files[@]+"${shell_files[@]}"} ${bash_files[@]+"${bash_files[@]}"})"
if [[ -n "$glued" ]]; then
  printf '%s\n' "$glued" >&2
  echo "a non-ASCII character right after \$name: write \${name}, or bash 3.2 reads it as part of the name" >&2
  failed=1
fi

# In "${name/pattern/replacement}", bash 3.2 keeps the backslash of "\/" in the replacement, so
# "${a/x/b\/c}" gives "b\/c" there and "b/c" elsewhere. Put such a replacement in a variable.
escaped="$(perl -ne 'print "$ARGV:$.: $_" if !/^\s*#/ && /\$\{[A-Za-z_][A-Za-z0-9_]*\/\/?(?:\\.|[^\/}])*\/(?:\\.|[^}])*?\\\//; close ARGV if eof' \
  ${shell_files[@]+"${shell_files[@]}"} ${bash_files[@]+"${bash_files[@]}"})"
if [[ -n "$escaped" ]]; then
  printf '%s\n' "$escaped" >&2
  echo 'an escaped "\/" in the replacement of ${name/.../...}: put the replacement in a variable, or bash 3.2 keeps the backslash' >&2
  failed=1
fi

# awk compares strings with strcoll on macOS: in en_US.UTF-8 many Chinese names sort equal, so
# '$2 == name' matches all of them. In the scripts of agents/, a line that compares a -v variable
# with == or != must run awk with LC_ALL=C, which compares bytes.
collated="$(perl -ne '
  if (!/^\s*#/ && /\bawk\b/ && !/LC_ALL=C/) {
    my @names = /-v\s*([A-Za-z_][A-Za-z0-9_]*)=/g;
    for my $name (@names) {
      if (/(?:==|!=)\s*\Q$name\E\b/ || /\b\Q$name\E\s*(?:==|!=)/) { print "$ARGV:$.: $_"; last }
    }
  }
  close ARGV if eof' $(printf '%s\n' ${shell_files[@]+"${shell_files[@]}"} ${bash_files[@]+"${bash_files[@]}"} | grep '^agents/' || true))"
if [[ -n "$collated" ]]; then
  printf '%s\n' "$collated" >&2
  echo "awk compares a -v variable with == or != without LC_ALL=C: on macOS it compares by collation, and Chinese names can be equal" >&2
  failed=1
fi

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
