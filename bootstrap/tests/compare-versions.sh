#!/usr/bin/env bash
# Print a Markdown table of the versions macOS (Homebrew) and Ubuntu get for each tool.
# Run on Ubuntu after bootstrap. It only reports: differences never fail the run.
# GitHub warnings go to stderr, so stdout can be written to the job summary.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS_FILE="${TOOLS_FILE:-${REPO_DIR}/bootstrap/tools.tsv}"

homebrew_version() {
  local kind json
  for kind in formula cask; do
    json="$(curl -fsSL --retry 2 "https://formulae.brew.sh/api/${kind}/$1.json" 2>/dev/null)" || continue
    if [[ "$kind" == formula ]]; then
      printf '%s\n' "$json" | sed -n 's/.*"versions":{"stable":"\([^"]*\)".*/\1/p' | head -n 1
    else
      printf '%s\n' "$json" | grep -o '"version":"[^"]*"' | head -n 1 | sed 's/.*:"\([^",]*\).*/\1/'
    fi
    return 0
  done
}

# Candidate version without the Debian epoch and revision.
apt_version() {
  apt-cache policy "$1" 2>/dev/null | sed -n 's/^  Candidate: //p' |
    sed -e 's/^[0-9]*://' -e 's/-[^-]*$//' -e 's/+.*//' | grep -v '^(none)$'
}

# Version reported by the binary that bootstrap installed in ~/.local/bin.
release_version() {
  local binary="${HOME}/.local/bin/$1"
  [[ -x "$binary" ]] || return 0
  "$binary" "$2" 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+[a-z]?' | head -n 1
}

# Keep the first N parts of a version, for example 2 parts of 3.8a give 3.8a.
version_prefix() {
  printf '%s\n' "$1" | cut -d. -f"1-$2"
}

printf '### Tool versions by platform\n\n'
printf '| Tool | macOS (Homebrew) | Ubuntu | Ubuntu source | Result |\n|---|---|---|---|---|\n'

while IFS='|' read -r name kind package command health platform label fallback; do
  [[ "$kind" == brew && "$platform" == macos ]] || continue
  row="$(awk -F'|' -v n="$name" '$1 == n && $6 == "ubuntu"' "$TOOLS_FILE")"
  [[ -n "$row" ]] || continue
  IFS='|' read -r _ ubuntu_kind ubuntu_package ubuntu_command ubuntu_health _ <<<"$row"

  mac="$(homebrew_version "$package")"
  if [[ "$ubuntu_kind" == apt ]]; then
    # apt is expected to lag a little, so only a different major version matters.
    ubuntu="$(apt_version "$ubuntu_package")" parts=1
  else
    ubuntu="$(release_version "$ubuntu_command" "$ubuntu_health")" parts=2
  fi

  if [[ -z "$mac" || -z "$ubuntu" ]]; then
    result='not compared'
  elif [[ "$mac" == "$ubuntu" ]]; then
    result='same'
  elif [[ "$(version_prefix "$mac" "$parts")" == "$(version_prefix "$ubuntu" "$parts")" ]]; then
    result='close'
  else
    result='**different**'
    printf '::warning title=Platform versions differ::%s: macOS %s, Ubuntu %s (%s)\n' "$name" "$mac" "$ubuntu" "$ubuntu_kind" >&2
  fi
  printf '| %s | %s | %s | %s | %s |\n' "$name" "${mac:--}" "${ubuntu:--}" "$ubuntu_kind" "$result"
done <"$TOOLS_FILE"
