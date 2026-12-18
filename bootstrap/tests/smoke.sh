#!/usr/bin/env bash

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BOOTSTRAP_ENTRY="${REPO_DIR}/bootstrap.sh"
TEST_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-bootstrap-test.XXXXXX")"

cleanup() {
  rm -rf "$TEST_TMP_DIR"
}
trap cleanup EXIT

fail() {
  echo "bootstrap smoke test failed: $*" >&2
  exit 1
}

assert_contains() {
  local file=$1 pattern=$2
  grep -Eq -e "$pattern" "$file" || fail "${file} does not contain ${pattern}"
}

assert_not_contains() {
  local file=$1 pattern=$2
  if grep -Eq -e "$pattern" "$file"; then
    fail "${file} unexpectedly contains ${pattern}"
  fi
}

"$BOOTSTRAP_ENTRY" --list > "${TEST_TMP_DIR}/list.txt"
assert_contains "${TEST_TMP_DIR}/list.txt" '^codex[[:space:]]+npm[[:space:]]+all'

BOOTSTRAP_OS_OVERRIDE=macos "$BOOTSTRAP_ENTRY" --dry-run --only codex > "${TEST_TMP_DIR}/macos-codex.txt"
assert_contains "${TEST_TMP_DIR}/macos-codex.txt" 'node[[:space:]]+brew[[:space:]]+node'
assert_contains "${TEST_TMP_DIR}/macos-codex.txt" 'npm[[:space:]]+npm[[:space:]]+npm@latest'
assert_contains "${TEST_TMP_DIR}/macos-codex.txt" 'codex[[:space:]]+npm[[:space:]]+@openai/codex@latest'
assert_not_contains "${TEST_TMP_DIR}/macos-codex.txt" 'nodesource-current'

BOOTSTRAP_OS_OVERRIDE=ubuntu "$BOOTSTRAP_ENTRY" --dry-run --only codex > "${TEST_TMP_DIR}/ubuntu-codex.txt"
assert_contains "${TEST_TMP_DIR}/ubuntu-codex.txt" 'node[[:space:]]+custom[[:space:]]+nodesource-current'
assert_contains "${TEST_TMP_DIR}/ubuntu-codex.txt" 'npm[[:space:]]+npm[[:space:]]+npm@latest'
assert_not_contains "${TEST_TMP_DIR}/ubuntu-codex.txt" 'node[[:space:]]+brew'

BOOTSTRAP_OS_OVERRIDE=macos "$BOOTSTRAP_ENTRY" --dry-run --only sshfs > "${TEST_TMP_DIR}/macos-sshfs.txt"
for dependency in glib meson ninja pkgconf; do
  assert_contains "${TEST_TMP_DIR}/macos-sshfs.txt" "${dependency}[[:space:]]+brew"
done
assert_contains "${TEST_TMP_DIR}/macos-sshfs.txt" 'sshfs[[:space:]]+custom[[:space:]]+github-release'

BOOTSTRAP_OS_OVERRIDE=ubuntu "$BOOTSTRAP_ENTRY" --dry-run --only codex --skip node > "${TEST_TMP_DIR}/skip-node.txt"
assert_not_contains "${TEST_TMP_DIR}/skip-node.txt" 'node[[:space:]]+(brew|custom)'

# Optional tools, such as Tailscale, are only installed when asked for, with --only or --with.
for platform in macos ubuntu; do
  plan="${TEST_TMP_DIR}/${platform}-default.txt"
  BOOTSTRAP_OS_OVERRIDE="$platform" "$BOOTSTRAP_ENTRY" --dry-run > "$plan"
  assert_not_contains "$plan" '^[[:space:]]+tailscale[[:space:]]'
  assert_contains "$plan" 'Not installed by default: .*tailscale.*\(add with --with tailscale\)'
  for selection in "--only tailscale" "--with tailscale"; do
    plan="${TEST_TMP_DIR}/${platform}-${selection#--}.txt"
    plan="${plan// /-}"
    # shellcheck disable=SC2086 # the selection is two words
    BOOTSTRAP_OS_OVERRIDE="$platform" "$BOOTSTRAP_ENTRY" --dry-run $selection > "$plan"
    assert_contains "$plan" '^[[:space:]]+tailscale[[:space:]]+custom'
    assert_contains "$plan" '^[[:space:]]+curl[[:space:]]+(brew|apt)'
    assert_not_contains "$plan" 'Not installed by default'
  done
  # --with adds to the default tools; --only installs nothing else.
  assert_contains "${TEST_TMP_DIR}/${platform}-with-tailscale.txt" '^[[:space:]]+git[[:space:]]+(brew|apt)'
  assert_contains "${TEST_TMP_DIR}/${platform}-with-tailscale.txt" '^[[:space:]]+tmux[[:space:]]'
  assert_not_contains "${TEST_TMP_DIR}/${platform}-only-tailscale.txt" '^[[:space:]]+(git|tmux)[[:space:]]'
  plan="${TEST_TMP_DIR}/${platform}-skip-tailscale.txt"
  BOOTSTRAP_OS_OVERRIDE="$platform" "$BOOTSTRAP_ENTRY" --dry-run --skip tailscale > "$plan" || fail "--skip tailscale failed on ${platform}"
  assert_not_contains "$plan" '^[[:space:]]+tailscale[[:space:]]'
done
if "$BOOTSTRAP_ENTRY" --dry-run --with nosuch > "${TEST_TMP_DIR}/with-unknown.txt" 2>&1; then
  fail "--with accepted an unknown tool"
fi
assert_contains "${TEST_TMP_DIR}/with-unknown.txt" 'Unknown tool name.*nosuch'
if "$BOOTSTRAP_ENTRY" --link --with tailscale > "${TEST_TMP_DIR}/link-with.txt" 2>&1; then
  fail "--link was combined with --with"
fi
assert_contains "${TEST_TMP_DIR}/link-with.txt" '--link cannot be combined with.*--with'
"$BOOTSTRAP_ENTRY" --list > "${TEST_TMP_DIR}/list-default.txt"
assert_contains "${TEST_TMP_DIR}/list-default.txt" '^NAME[[:space:]]+KIND[[:space:]]+PLATFORM[[:space:]]+DEFAULT[[:space:]]'
assert_contains "${TEST_TMP_DIR}/list-default.txt" '^tailscale[[:space:]]+custom[[:space:]]+all[[:space:]]+no[[:space:]]'
assert_contains "${TEST_TMP_DIR}/list-default.txt" '^git[[:space:]]+(brew|apt)[[:space:]]+(macos|ubuntu)[[:space:]]+yes[[:space:]]'
assert_not_contains "${TEST_TMP_DIR}/list-default.txt" '^git[[:space:]]+(brew|apt)[[:space:]]+(macos|ubuntu)[[:space:]]+no[[:space:]]'

# The GitHub CLI is installed by default: Homebrew on macOS, its GitHub release on Ubuntu.
assert_contains "${TEST_TMP_DIR}/list-default.txt" '^gh[[:space:]]+brew[[:space:]]+macos[[:space:]]+yes[[:space:]]+gh[[:space:]]'
assert_contains "${TEST_TMP_DIR}/list-default.txt" '^gh[[:space:]]+custom[[:space:]]+ubuntu[[:space:]]+yes[[:space:]]+github-release[[:space:]]'
[[ "$(grep -c '^gh[[:space:]]' "${TEST_TMP_DIR}/list-default.txt")" -eq 2 ]] || fail "--list does not have exactly two gh rows"
plan="${TEST_TMP_DIR}/ubuntu-gh.txt"
BOOTSTRAP_OS_OVERRIDE=ubuntu "$BOOTSTRAP_ENTRY" --dry-run --only gh > "$plan" || fail "--only gh failed on ubuntu"
assert_contains "$plan" '^[[:space:]]+gh[[:space:]]+custom[[:space:]]+github-release[[:space:]]'
assert_contains "$plan" '^[[:space:]]+curl[[:space:]]+apt[[:space:]]'
plan="${TEST_TMP_DIR}/macos-gh.txt"
BOOTSTRAP_OS_OVERRIDE=macos "$BOOTSTRAP_ENTRY" --dry-run --only gh > "$plan" || fail "--only gh failed on macos"
assert_contains "$plan" '^[[:space:]]+gh[[:space:]]+brew[[:space:]]+gh[[:space:]]'
assert_not_contains "$plan" 'github-release'

# Every tool must be managed on both platforms, except helpers only one of them needs:
# SSHFS build tools and the input-method switcher on macOS, system packages on Ubuntu.
single_platform="$(awk -F'|' '
  /^#/ || NF < 8 || $6 == "all" { next }
  { seen[$1] = seen[$1] $6 }
  END { for (name in seen) if (seen[name] == "macos" || seen[name] == "ubuntu") print name }
' "${REPO_DIR}/bootstrap/tools.tsv")"
single_platform="$(printf '%s\n' "$single_platform" |
  grep -vxE 'glib|meson|ninja|pkgconf|im-select|xclip|build-essential|unzip|software-properties-common|fontconfig|file' || true)"
[[ -z "$single_platform" ]] || fail "tools managed on only one platform: ${single_platform}"

BOOTSTRAP_OS_OVERRIDE=macos "$BOOTSTRAP_ENTRY" --dry-run --only agy > "${TEST_TMP_DIR}/macos-agy.txt"
assert_contains "${TEST_TMP_DIR}/macos-agy.txt" 'agy[[:space:]]+brew[[:space:]]+antigravity-cli'
BOOTSTRAP_OS_OVERRIDE=ubuntu "$BOOTSTRAP_ENTRY" --dry-run --only agy > "${TEST_TMP_DIR}/ubuntu-agy.txt"
assert_contains "${TEST_TMP_DIR}/ubuntu-agy.txt" 'agy[[:space:]]+custom[[:space:]]+official-release'

for platform in macos ubuntu; do
  BOOTSTRAP_OS_OVERRIDE="$platform" "$BOOTSTRAP_ENTRY" --dry-run --only claude > "${TEST_TMP_DIR}/${platform}-claude.txt"
  assert_contains "${TEST_TMP_DIR}/${platform}-claude.txt" 'claude[[:space:]]+custom[[:space:]]+official-native-installer'
  assert_contains "${TEST_TMP_DIR}/${platform}-claude.txt" 'curl[[:space:]]+(brew|apt)'
  assert_not_contains "${TEST_TMP_DIR}/${platform}-claude.txt" '(node|npm)[[:space:]]+(brew|custom|npm)'
done

for platform in macos ubuntu; do
  BOOTSTRAP_OS_OVERRIDE="$platform" "$BOOTSTRAP_ENTRY" --dry-run --only lark-cli > "${TEST_TMP_DIR}/${platform}-cli.txt"
  assert_contains "${TEST_TMP_DIR}/${platform}-cli.txt" 'lark-cli[[:space:]]+custom[[:space:]]+npx-official-install'
  assert_contains "${TEST_TMP_DIR}/${platform}-cli.txt" 'lark-skills[[:space:]]+custom'
done

if "$BOOTSTRAP_ENTRY" --dry-run --only not-a-managed-tool > /dev/null 2>&1; then
  fail "unknown tool selection was accepted"
fi
if "$BOOTSTRAP_ENTRY" --dry-run --force > /dev/null 2>&1; then
  fail "removed --force option was accepted"
fi
if BOOTSTRAP_OS_OVERRIDE=ubuntu "$BOOTSTRAP_ENTRY" --only git > /dev/null 2>&1; then
  fail "OS override was accepted outside dry-run mode"
fi

cat > "${TEST_TMP_DIR}/node-index.json" <<'EOF'
[
{"version":"v30.2.1","date":"2030-01-01"},
{"version":"v29.9.0","date":"2029-12-01"}
]
EOF

BOOTSTRAP_SOURCE_ONLY=1 . "$BOOTSTRAP_ENTRY"
RETRY_DELAY_SECONDS=0

# Network commands recover from short failures, stop after three attempts, do
# not repeat HTTP errors, and never emit partial downloads.
(
  curl() {
    calls=$((calls + 1))
    printf 'part%s' "$calls" > "$4"
    (( calls >= succeed_at )) || return "$curl_status"
  }
  calls=0 succeed_at=3 curl_status=56
  fetch_url https://example.invalid > "${TEST_TMP_DIR}/fetch.txt" 2> /dev/null || fail "retry did not recover"
  [[ "$(cat "${TEST_TMP_DIR}/fetch.txt")" == part3 ]] || fail "partial download was emitted"
  calls=0 succeed_at=9
  if fetch_url https://example.invalid > "${TEST_TMP_DIR}/fetch.txt" 2> /dev/null; then fail "failed download was accepted"; fi
  [[ $calls -eq 3 && ! -s "${TEST_TMP_DIR}/fetch.txt" ]] || fail "retry limit is wrong"
  calls=0 curl_status=22
  if fetch_url https://example.invalid > /dev/null 2>&1; then fail "HTTP error was accepted"; fi
  [[ $calls -eq 1 ]] || fail "HTTP error was retried"
)
# Prefix setup must not overwrite the user's registry setting.
(
  npm() { printf '%s\n' "$*" >> "${TEST_TMP_DIR}/npm-prefix.txt"; }
  mkdir() { return 0; }
  prepend_path_if_dir() { return 0; }
  ensure_npm_user_prefix
)
assert_not_contains "${TEST_TMP_DIR}/npm-prefix.txt" 'config set registry'

# A healthy npm CLI at the registry version is skipped; an older one is not.
(
  HOME="${TEST_TMP_DIR}/npm-home"
  mkdir -p "${HOME}/.npm-global/bin" "${HOME}/.npm-global/lib/node_modules/@scope/cli"
  printf '{"version":"1.2.3"}\n' > "${HOME}/.npm-global/lib/node_modules/@scope/cli/package.json"
  printf '#!/bin/sh\nexit 0\n' > "${HOME}/.npm-global/bin/scoped"
  chmod +x "${HOME}/.npm-global/bin/scoped"
  ensure_npm_user_prefix() { return 0; }
  refresh_command_paths() { return 0; }
  check_node_runtime() { return 0; }
  node() { printf '1.2.3\n'; }
  npm() { printf '%s\n' "$REGISTRY_VERSION"; }
  run_npm_global_install() { printf '%s\n' "$REGISTRY_VERSION" >> "${TEST_TMP_DIR}/npm-installs.txt"; }
  REGISTRY_VERSION=1.2.3
  install_npm_global_package @scope/cli@latest Scoped scoped --version > /dev/null
  REGISTRY_VERSION=1.2.4
  install_npm_global_package @scope/cli@latest Scoped scoped --version > /dev/null
)
[[ "$(cat "${TEST_TMP_DIR}/npm-installs.txt")" == 1.2.4 ]] || fail "npm current-version check is wrong"

# Release binaries are compared by exact version, not by prefix.
(
  HOME="${TEST_TMP_DIR}/release-home"
  mkdir -p "${HOME}/.local/bin"
  printf '#!/bin/sh\necho "NVIM v0.13.0"\n' > "${HOME}/.local/bin/nvim"
  chmod +x "${HOME}/.local/bin/nvim"
  release_is_current nvim 0.13.0 || fail "current release was not recognized"
  if release_is_current nvim 0.13; then fail "version prefix was treated as current"; fi
  if release_is_current nvim ""; then fail "empty version was treated as current"; fi
)

# The shared release installer picks the asset by architecture, installs every
# binary, cleans up, and keeps the old binary when the new one does not run.
(
  HOME="${TEST_TMP_DIR}/github-home"
  TMPDIR="${TEST_TMP_DIR}/github-tmp"
  mkdir -p "${HOME}/.local/bin" "$TMPDIR" "${TEST_TMP_DIR}/asset/demo-dir"
  UPDATE_ONLY=1
  detect_arch() { echo arm64; }
  latest_github_version() { echo 2.0.0; }
  curl() { printf '%s\n' "$2" >> "${TEST_TMP_DIR}/release-urls.txt"; cp "${TEST_TMP_DIR}/demo.tar.gz" "$4"; }
  make_asset() {
    printf '#!/bin/sh\necho "demo 2.0.0"\nexit %s\n' "$1" > "${TEST_TMP_DIR}/asset/demo-dir/demo"
    cp "${TEST_TMP_DIR}/asset/demo-dir/demo" "${TEST_TMP_DIR}/asset/demo-dir/helper"
    chmod +x "${TEST_TMP_DIR}"/asset/demo-dir/*
    tar -C "${TEST_TMP_DIR}/asset" -czf "${TEST_TMP_DIR}/demo.tar.gz" demo-dir
  }
  install_demo() { install_github_release Demo owner/demo "demo_{version}_x86.tar.gz" "demo_{version}_arm.tar.gz" demo helper; }
  printf 'old\n' > "${HOME}/.local/bin/demo"
  make_asset 1
  if install_demo; then fail "broken release binary was accepted"; fi
  grep -qx old "${HOME}/.local/bin/demo" || fail "broken release replaced the installed binary"
  make_asset 0
  install_demo || fail "release install failed"
  "${HOME}/.local/bin/helper" > /dev/null || fail "secondary release binary was not installed"
  install_demo || fail "current release check failed"
  [[ "$(grep -c '^https://github.com/owner/demo/releases/download/v2.0.0/demo_2.0.0_arm.tar.gz$' "${TEST_TMP_DIR}/release-urls.txt")" -eq 2 ]] || fail "release asset URL or current-version skip is wrong"
  [[ -z "$(ls -A "$TMPDIR")" ]] || fail "release temporary files were not removed"
)

# Fonts matching an upstream Git blob are kept; others are downloaded, and a
# failed download leaves the installed file alone.
(
  font="${TEST_TMP_DIR}/font.ttf"
  printf 'same' > "$font"
  tree="{\"sha\": \"$(git hash-object --no-filters "$font")\"}"
  curl() { printf 'new' > "$4"; return "$CURL_RESULT"; }
  CURL_RESULT=0
  install_font_file url "$font" "$tree"
  [[ "$(cat "$font")" == same ]] || fail "current font was downloaded again"
  CURL_RESULT=1
  if install_font_file url "$font" '{"sha": "other"}'; then fail "failed font download was accepted"; fi
  [[ "$(cat "$font")" == same && ! -e "${font}.part" ]] || fail "failed download damaged the font"
  CURL_RESULT=0
  install_font_file url "$font" '{"sha": "other"}'
  [[ "$(cat "$font")" == new ]] || fail "outdated font was not replaced"
)

# Lark skills are current only when every upstream folder hash is locked.
if command -v node > /dev/null 2>&1; then
  (
    HOME="${TEST_TMP_DIR}/skills-home"
    mkdir -p "${HOME}/.agents/skills/lark-a"
    touch "${HOME}/.agents/skills/lark-a/SKILL.md"
    printf '{"skills":{"lark-a":{"skillFolderHash":"abc"}}}' > "${HOME}/.agents/.skill-lock.json"
    fetch_github_api() { printf '%s' "$TREE"; }
    TREE='{"tree":[{"path":"lark-a","type":"tree","sha":"abc"},{"path":"README.md","type":"blob","sha":"x"}]}'
    lark_skills_are_current || fail "current Lark skills were not recognized"
    TREE='{"tree":[{"path":"lark-a","type":"tree","sha":"def"}]}'
    if lark_skills_are_current; then fail "changed Lark skill was missed"; fi
    TREE='{"tree":[{"path":"lark-a","type":"tree","sha":"abc"},{"path":"lark-b","type":"tree","sha":"abc"}]}'
    if lark_skills_are_current; then fail "new Lark skill was missed"; fi
    TREE='not json'
    if lark_skills_are_current; then fail "invalid response was treated as current"; fi
  )
fi

# Extra copies of a managed command are reported; links to the same file are not.
(
  for dir in first second linked; do mkdir -p "${TEST_TMP_DIR}/dup/${dir}"; done
  for dir in first second; do
    printf '#!/bin/sh\n' > "${TEST_TMP_DIR}/dup/${dir}/codex"
    chmod +x "${TEST_TMP_DIR}/dup/${dir}/codex"
  done
  ln -s ../first/codex "${TEST_TMP_DIR}/dup/linked/codex"
  CURRENT_OS=macos
  PATH="${TEST_TMP_DIR}/dup/first:${TEST_TMP_DIR}/dup/linked:${TEST_TMP_DIR}/dup/second"
  warn_duplicate_manifest_row codex npm pkg codex --version all Codex "" > "${TEST_TMP_DIR}/dup.txt"
)
assert_contains "${TEST_TMP_DIR}/dup.txt" 'extra copy at .*/second/codex'
assert_not_contains "${TEST_TMP_DIR}/dup.txt" 'extra copy at .*/linked/codex'

# The SSHFS version comes from the binary itself.
(
  sshfs() { printf 'macFUSE mount version 5.5.0\nSSHFS version 3.7.6\nFUSE library version 3.18.3\n' >&2; return 1; }
  [[ "$(installed_sshfs_version)" == 3.7.6 ]] || fail "SSHFS version parser is wrong"
)

# A failed Homebrew batch is retried per formula and reports only the broken one.
(
  fake_brew() { shift; case " $* " in *" broken "*) return 1 ;; esac; }
  BREW_BIN=fake_brew
  run_brew_batch install good broken > /dev/null
  [[ $INSTALL_FAILURE_COUNT -eq 1 && "${INSTALL_FAILURE_MESSAGES[0]}" == broken:* ]] || fail "Homebrew batch fallback is wrong"
)
line_list_contains $'node\npkgconf' node || fail "installed formula was not matched"
if line_list_contains $'node@20\npkgconf' node; then fail "partial formula name was matched"; fi

# Linking must move real files aside instead of deleting them.
link_home="${TEST_TMP_DIR}/link-home"
mkdir -p "${link_home}/.config/nvim"
printf 'mine\n' > "${link_home}/.config/nvim/init.lua"
(
  HOME="$link_home"
  LINK_BACKUP_DIR="${HOME}/.local/state/dotfiles-backup/test"
  need_cmd() { [[ "$1" != ya ]]; } # Yazi plugins would be downloaded
  link_dotfiles > /dev/null
)
[[ -L "${link_home}/.config/nvim" && -L "${link_home}/.zshrc" ]] || fail "--link did not link the dotfiles"
[[ -x "${link_home}/.local/bin/agent-msg" ]] || fail "--link did not link agent-msg"
grep -qx mine "${link_home}"/.local/state/dotfiles-backup/*/.config/nvim/init.lua || fail "--link did not back up existing config"
if "$BOOTSTRAP_ENTRY" --link --only git > /dev/null 2>&1; then fail "--link was combined with --only"; fi

# Own skills are linked one by one; skills from elsewhere are never replaced.
(
  HOME="${TEST_TMP_DIR}/own-skills-home"
  AGENTS_DIR="${TEST_TMP_DIR}/own-agents"
  mkdir -p "${AGENTS_DIR}"/skills/{mine,taken,draft} "${HOME}/.agents/skills/taken" "${HOME}/.claude/skills"
  touch "${AGENTS_DIR}"/skills/{mine,taken}/SKILL.md "${HOME}/.agents/skills/taken/theirs"
  ln -s /nowhere "${HOME}/.claude/skills/foreign"
  link_agent_skills > "${TEST_TMP_DIR}/own-skills.txt"
  [[ -f "${HOME}/.agents/skills/mine/SKILL.md" && -f "${HOME}/.claude/skills/mine/SKILL.md" ]] || fail "own skill was not linked"
  [[ -f "${HOME}/.agents/skills/taken/theirs" ]] || fail "an existing skill was replaced"
  [[ ! -e "${HOME}/.claude/skills/draft" ]] || fail "a folder without SKILL.md was linked"
  rm -r "${AGENTS_DIR}/skills/mine"
  link_agent_skills > /dev/null
  [[ ! -L "${HOME}/.claude/skills/mine" && -L "${HOME}/.claude/skills/foreign" ]] || fail "stale skill cleanup is wrong"
)
assert_contains "${TEST_TMP_DIR}/own-skills.txt" 'taken already exists'

# MCP entries: add, skip when current, update, keep the user's own, and remove old ones.
validate_mcp_manifest || fail "agents/mcp.tsv is invalid"
(
  HOME="${TEST_TMP_DIR}/mcp-home"
  MCP_MANIFEST="${TEST_TMP_DIR}/mcp.tsv"
  MCP_STATE_FILE="${HOME}/state/agent-mcp.tsv"
  mkdir -p "${HOME}/config/claude" "${HOME}/config/codex"
  link_agent_commands() { return 0; }
  need_cmd() { [[ "$1" != agy ]]; }
  fake_agent() {
    local agent=$1 name
    shift 2
    case "$1" in
      get) [[ -e "${HOME}/config/${agent}/$2" ]] ;;
      add)
        printf '%s %s\n' "$agent" "$*" >> "${HOME}/calls"
        name=$2
        [[ "$name" != --scope ]] || name=$4
        [[ "$name" != --transport ]] || name=$6
        touch "${HOME}/config/${agent}/${name}"
        ;;
      remove) printf '%s %s\n' "$agent" "$*" >> "${HOME}/calls"; rm "${HOME}/config/${agent}/${*: -1}" ;;
    esac
  }
  claude() { fake_agent claude "$@"; }
  codex() { fake_agent codex "$@"; }
  sync() { : > "${HOME}/calls"; install_agent_mcps > "${HOME}/out" || fail "MCP setup failed"; }

  printf 'own|stdio|claude,codex,agy|~/bin/own mcp\nweb|http|codex|https://example.invalid/mcp\n' > "$MCP_MANIFEST"
  touch "${HOME}/config/claude/own"
  sync
  [[ "$(cat "${HOME}/calls")" == "codex add own -- ${HOME}/bin/own mcp"$'\n'"codex add web --url https://example.invalid/mcp" ]] || fail "MCP add is wrong: $(cat "${HOME}/calls")"
  grep -q 'own entry' "${HOME}/out" || fail "the user's own MCP entry was not reported"
  sync
  [[ ! -s "${HOME}/calls" ]] || fail "current MCP entries were changed"
  printf 'own|stdio|claude,codex|~/bin/own new\n' > "$MCP_MANIFEST"
  sync
  [[ "$(cat "${HOME}/calls")" == "codex remove own"$'\n'"codex add own -- ${HOME}/bin/own new"$'\n'"codex remove web" ]] || fail "MCP update is wrong: $(cat "${HOME}/calls")"
  [[ -e "${HOME}/config/claude/own" ]] || fail "the user's own MCP entry was removed"
  printf 'bad row\n' > "$MCP_MANIFEST"
  if install_agent_mcps > /dev/null 2>&1; then fail "invalid MCP manifest was accepted"; fi
)

# Third-party skills: install, skip, update, change the selection, remove, keep the user's own.
validate_skills_manifest || fail "agents/skills.tsv is invalid"
if command -v node > /dev/null 2>&1; then
  (
    HOME="${TEST_TMP_DIR}/third-skills-home"
    SKILLS_MANIFEST="${TEST_TMP_DIR}/skills.tsv"
    SKILLS_STATE_FILE="${HOME}/state/agent-skills.tsv"
    mkdir -p "${HOME}/.agents"
    lock() { printf '{"skills":{"manual":{"source":"me/manual"}%s}}' "$1" > "${HOME}/.agents/.skill-lock.json"; }
    lock ''
    npx() {
      shift 2
      printf '%s\n' "$*" >> "${HOME}/calls"
      case "$1" in add) lock ',"draw":{"source":"a/draw"}' ;; remove) lock '' ;; esac
    }
    run() { : > "${HOME}/calls"; install_agent_skills > "${HOME}/out" || fail "skills setup failed"; }
    called() { [[ "$(cat "${HOME}/calls")" == "$1" ]] || fail "skills: expected '$1', got '$(cat "${HOME}/calls")'"; }
    UPDATE_ONLY=0
    printf 'a/draw|*\nme/manual|*\n' > "$SKILLS_MANIFEST"
    run; called 'add a/draw -g -y --agent claude-code codex --skill *'
    grep -q 'installed by hand' "${HOME}/out" || fail "manual skills were not reported"
    run; called ''
    UPDATE_ONLY=1
    run; called 'update -g -y --source a/draw'
    printf 'a/draw|draw,other\n' > "$SKILLS_MANIFEST"
    run; called $'remove -g -y draw\nadd a/draw -g -y --agent claude-code codex --skill draw other'
    printf '# empty\n' > "$SKILLS_MANIFEST"
    run; called 'remove -g -y draw'
    run; called ''
    printf 'https://example.invalid/x|*\n' > "$SKILLS_MANIFEST"
    if install_agent_skills > /dev/null 2>&1; then fail "invalid skills manifest was accepted"; fi
  )
fi

NODE_TARGET_MAJOR=""
NODE_RELEASE_INDEX="file://${TEST_TMP_DIR}/node-index.json"
resolve_node_target_major
[[ "$NODE_TARGET_MAJOR" == 30 ]] || fail "latest Node.js major parser returned ${NODE_TARGET_MAJOR}"

touch "${TEST_TMP_DIR}/tailscale.plist"
plutil() {
  printf '9.8.7\n'
}
pkgutil() {
  fail "pkgutil fallback ran even though plutil succeeded"
}
[[ "$(installed_tailscale_macos_version "${TEST_TMP_DIR}/tailscale.plist")" == 9.8.7 ]] || fail "Tailscale plist version detection failed"
plutil() {
  return 1
}
pkgutil() {
  printf 'package-id: com.tailscale.ipn.macsys\nversion: 8.7.6\n'
}
[[ "$(installed_tailscale_macos_version "${TEST_TMP_DIR}/tailscale.plist")" == 8.7.6 ]] || fail "Tailscale receipt version fallback failed"
unset -f plutil pkgutil

sudo() {
  printf '%s\n' "$*" >> "${TEST_TMP_DIR}/sudo-calls.txt"
}
SUDO_SESSION_STARTED=0
SUDO_KEEPALIVE_PID=""
SUDO_KEEPALIVE_INTERVAL_SECONDS=1
ensure_sudo_session > /dev/null
ensure_sudo_session > /dev/null
[[ $SUDO_SESSION_STARTED -eq 1 ]] || fail "sudo session did not start"
[[ "$(grep -c '^-v$' "${TEST_TMP_DIR}/sudo-calls.txt")" -eq 1 ]] || fail "sudo authenticated more than once"
stop_sudo_session
[[ $SUDO_SESSION_STARTED -eq 0 ]] || fail "sudo session did not stop"
assert_contains "${TEST_TMP_DIR}/sudo-calls.txt" '^-k$'
# apt must not stop for questions.
run_apt_get install example > /dev/null
assert_contains "${TEST_TMP_DIR}/sudo-calls.txt" 'DEBIAN_FRONTEND=noninteractive .*apt-get -y .*--force-confold install example'
stop_sudo_session
unset -f sudo
# After a wrong password, nothing asks a second time.
(
  sudo() { echo asked >> "${TEST_TMP_DIR}/sudo-refused.txt"; return 1; }
  SUDO_SESSION_STARTED=0 SUDO_SESSION_FAILED=0
  ! run_sudo true > /dev/null || fail "a refused sudo session was used"
  ! run_sudo true > /dev/null || fail "a refused sudo session was used"
  [[ "$(grep -c asked "${TEST_TMP_DIR}/sudo-refused.txt")" == 1 ]] || fail "the password was asked again"
)
# Everything that needs the user comes before the installation.
(
  export HOME="${TEST_TMP_DIR}/first-home" SHELL=/bin/sh
  mkdir -p "$HOME"
  INTERACTIVE=1 UPDATE_ONLY=0 CURRENT_OS=ubuntu SUDO_SESSION_STARTED=0 SUDO_SESSION_FAILED=0
  needs_admin_ubuntu() { return 1; }
  sudo() { echo "$*" >> "${TEST_TMP_DIR}/first-calls.txt"; }
  ask_user_first < <(printf '%s\n' 'Test User' 'test@example.invalid') > "${TEST_TMP_DIR}/first.txt"
  assert_contains "${TEST_TMP_DIR}/first.txt" 'No more questions'
  assert_contains "${TEST_TMP_DIR}/first-calls.txt" '^-v$' # for the default shell
  configure_git_identity < /dev/null
  set_default_shell_to_zsh < /dev/null > /dev/null
  [[ "$(git config --global user.name)" == 'Test User' ]] || fail "the Git name was not set"
  [[ "$(git config --global user.email)" == test@example.invalid ]] || fail "the Git email was not set"
  ! need_cmd zsh || assert_contains "${TEST_TMP_DIR}/first-calls.txt" '^chsh -s '
  [[ "$(grep -c '^-v$' "${TEST_TMP_DIR}/first-calls.txt")" == 1 ]] || fail "the password was asked more than once"
  stop_sudo_session
)
# Questions belong into ask_user_first; elsewhere they would stop an unattended installation.
[[ "$(cat "${REPO_DIR}"/bootstrap.sh "${REPO_DIR}"/bootstrap/{workflow.sh,lib/*.sh,platforms/*.sh,installers/*.sh,custom/*.sh} | grep -cE '\[Y/n\]|read -r (reply|answer)')" == 0 ]] || fail "a step still asks for a confirmation"
(
  fake_brew() { echo "checked=${HOMEBREW_SUDO_CHECKED:-}" ; }
  ensure_sudo_session() { return 0; }
  [[ "$(brew_with_sudo fake_brew)" == checked=1 ]] || fail "Homebrew would drop the sudo session"
  ensure_sudo_session() { return 1; }
  ! brew_with_sudo fake_brew > /dev/null || fail "Homebrew ran without the sudo session it needs"
)

INSTALL_FAILURE_COUNT=0
INSTALL_FAILURE_MESSAGES=()
run_optional_step "expected failure" false
[[ $INSTALL_FAILURE_COUNT -eq 1 ]] || fail "optional failure was not recorded"
if print_bootstrap_result > /dev/null; then
  fail "failure summary returned success"
fi

clone_or_update_repo() {
  [[ "$1" != https://github.com/ohmyzsh/ohmyzsh.git ]]
}
ONLY_TOOLS=shell-framework
SKIP_TOOLS=""
if install_shell_framework; then
  fail "shell framework installer masked a repository failure"
fi

# A tmux server that still runs another version is reported, and nothing else is.
(
  tmux() {
    case "$1" in
      -V) echo "tmux 3.8a" ;;
      display-message) [[ -n "$server" ]] && echo "$server" ;;
      *) fail "bootstrap changed the tmux server: $*" ;;
    esac
  }
  ONLY_TOOLS=tmux
  server=3.6
  [[ "$(warn_outdated_tmux_server)" == *"Restart tmux to use 3.8a"*"still 3.6"* ]] || fail "an outdated tmux server was not reported"
  for server in 3.8a ""; do
    [[ -z "$(warn_outdated_tmux_server)" ]] || fail "tmux server '${server}' was reported"
  done
)

original_tools_manifest=$TOOLS_MANIFEST
printf '%s\n' 'broken|npm|package|command|--version|all|Missing fallback column' > "${TEST_TMP_DIR}/invalid-tools.tsv"
TOOLS_MANIFEST="${TEST_TMP_DIR}/invalid-tools.tsv"
if validate_manifests > /dev/null 2>&1; then
  fail "invalid manifest field count was accepted"
fi
TOOLS_MANIFEST=$original_tools_manifest

# Steps after the installation do not end bootstrap: without git, the identity the user gave is
# reported as a failure and shown as commands to run later.
(
  HOME="${TEST_TMP_DIR}/home-git"
  mkdir -p "$HOME"
  git() { return 127; }
  INSTALL_FAILURE_COUNT=0
  INSTALL_FAILURE_MESSAGES=()
  GIT_NAME_ANSWER="Test User"
  GIT_EMAIL_ANSWER=""
  configure_git_identity > "${TEST_TMP_DIR}/git-identity.txt" 2>&1 || fail "configure_git_identity failed without git"
  [[ $INSTALL_FAILURE_COUNT -eq 1 ]] || fail "a missing git was not recorded as a failure: ${INSTALL_FAILURE_COUNT}"
  assert_contains "${TEST_TMP_DIR}/git-identity.txt" 'git config --global user.name "?Test User"?'
  assert_not_contains "${TEST_TMP_DIR}/git-identity.txt" 'user.email'
  [[ ! -e "${HOME}/.gitconfig" ]] || fail "the identity was written without git"
)

# Without zsh, the default shell stays and the user is told how to install it. Nothing may change
# the shell here, so chsh and sudo fail the test.
mkdir -p "${TEST_TMP_DIR}/no-zsh"
for platform in macos ubuntu; do
  for interactive in 0 1; do
    (
      PATH="${TEST_TMP_DIR}/no-zsh"
      SHELL=/bin/bash
      CURRENT_OS=$platform
      INTERACTIVE=$interactive
      run_sudo() { fail "the default shell was changed: $*"; }
      sudo() { fail "the default shell was changed: $*"; }
      chsh() { fail "the default shell was changed: $*"; }
      ! need_cmd zsh || fail "zsh is still found"
      set_default_shell_to_zsh > "${TEST_TMP_DIR}/no-zsh-${platform}-${interactive}.txt" 2>&1 || fail "set_default_shell_to_zsh failed without zsh"
    ) || exit 1
    output="${TEST_TMP_DIR}/no-zsh-${platform}-${interactive}.txt"
    sed $'s/\x1b\\[[0-9;]*m//g' "$output" > "${output}.plain"
    assert_contains "${output}.plain" 'WARN.*Default shell unchanged'
    assert_contains "${output}.plain" 'zsh is not installed'
    assert_contains "${output}.plain" './bootstrap.sh --only zsh'
    if [[ $platform == macos ]]; then
      assert_contains "${output}.plain" 'brew install zsh'
    else
      assert_contains "${output}.plain" 'apt-get install( -y)? zsh'
    fi
  done
done

# Tailscale is optional, so its absence is a note and not a warning.
if [[ ! -d /Applications/Tailscale.app ]]; then
  (
    PATH="${TEST_TMP_DIR}/no-zsh"
    print_post_install_notes > "${TEST_TMP_DIR}/notes.txt" 2>&1 || fail "print_post_install_notes failed"
  ) || exit 1
  sed $'s/\x1b\\[[0-9;]*m//g' "${TEST_TMP_DIR}/notes.txt" > "${TEST_TMP_DIR}/notes.plain"
  assert_contains "${TEST_TMP_DIR}/notes.plain" 'INFO.*Tailscale is optional'
  assert_contains "${TEST_TMP_DIR}/notes.plain" './bootstrap.sh --only tailscale'
  assert_not_contains "${TEST_TMP_DIR}/notes.plain" 'WARN.*Tailscale'
fi

# A link that fails is reported, and the others are still made. Everything happens in a temporary
# HOME; ya is left out of PATH, so a selected Yazi without it is warned about and nothing installs
# plugins.
mkdir -p "${TEST_TMP_DIR}/no-ya"
for dir in /usr/bin /bin; do
  for command_path in "$dir"/*; do
    name=${command_path##*/}
    [[ -f "$command_path" && -x "$command_path" && $name != ya && $name != yazi ]] || continue
    ln -sfn "$command_path" "${TEST_TMP_DIR}/no-ya/${name}"
  done
done
eval "original_link_managed() $(declare -f link_managed | tail -n +2)"
for yazi in selected skipped; do
  (
    HOME="${TEST_TMP_DIR}/home-links-${yazi}"
    PATH="${TEST_TMP_DIR}/no-ya"
    LINK_BACKUP_DIR="${HOME}/backup"
    mkdir -p "$HOME"
    link_managed() {
      [[ "$2" != "${HOME}/.tmux.conf" ]] || { echo "Permission denied" >&2; return 1; }
      original_link_managed "$@"
    }
    ONLY_TOOLS="" WITH_TOOLS="" SKIP_TOOLS=""
    [[ $yazi == selected ]] || SKIP_TOOLS=yazi
    INSTALL_FAILURE_COUNT=0
    INSTALL_FAILURE_MESSAGES=()
    link_dotfiles > "${TEST_TMP_DIR}/links-${yazi}.txt" 2>&1 || fail "link_dotfiles failed when one link failed"
    [[ $INSTALL_FAILURE_COUNT -eq 1 ]] || fail "the failed link was not recorded: ${INSTALL_FAILURE_COUNT}"
    for link in .zshrc .zprofile .config/nvim .config/yazi .config/tmux; do
      [[ -L "${HOME}/${link}" ]] || fail "${link} was not linked after another link failed"
    done
    [[ ! -e "${HOME}/.tmux.conf" ]] || fail "the failing link was made"
  ) || exit 1
  sed $'s/\x1b\\[[0-9;]*m//g' "${TEST_TMP_DIR}/links-${yazi}.txt" > "${TEST_TMP_DIR}/links-${yazi}.plain"
  assert_contains "${TEST_TMP_DIR}/links-${yazi}.plain" 'WARN.*\.tmux\.conf|\.tmux\.conf.*WARN'
  if [[ $yazi == selected ]]; then
    assert_contains "${TEST_TMP_DIR}/links-${yazi}.plain" 'WARN.*([Yy]azi|ya)'
    assert_contains "${TEST_TMP_DIR}/links-${yazi}.plain" './bootstrap.sh --link'
  else
    assert_not_contains "${TEST_TMP_DIR}/links-${yazi}.plain" 'WARN.*([Yy]azi|ya)'
  fi
done

# A prefix folder that cannot be made is a failure, not the end of bootstrap.
(
  HOME="${TEST_TMP_DIR}/home-npm"
  npm() { fail "npm ran without its prefix folder: $*"; }
  mkdir() { return 1; }
  INSTALL_FAILURE_COUNT=0
  INSTALL_FAILURE_MESSAGES=()
  ensure_npm_user_prefix > /dev/null 2>&1 || fail "ensure_npm_user_prefix failed when mkdir failed"
  [[ $INSTALL_FAILURE_COUNT -eq 1 ]] || fail "the npm prefix failure was not recorded: ${INSTALL_FAILURE_COUNT}"
)

# Without git, nothing is asked: the input is left alone, and the user is told how to set it later.
(
  HOME="${TEST_TMP_DIR}/home-ask"
  git() { return 127; }
  GIT_NAME_ANSWER="" GIT_EMAIL_ANSWER=""
  printf 'Typed Name\ntyped@example.invalid\n' > "${TEST_TMP_DIR}/ask-input.txt"
  {
    ask_git_identity > "${TEST_TMP_DIR}/ask-git.txt" 2>&1 || fail "ask_git_identity failed without git"
    read -r left || true
  } < "${TEST_TMP_DIR}/ask-input.txt"
  [[ -z "$GIT_NAME_ANSWER$GIT_EMAIL_ANSWER" ]] || fail "the identity was asked without git: ${GIT_NAME_ANSWER} ${GIT_EMAIL_ANSWER}"
  [[ "$left" == "Typed Name" ]] || fail "ask_git_identity read the input without git"
  assert_contains "${TEST_TMP_DIR}/ask-git.txt" 'git config --global user\.name'
  assert_not_contains "${TEST_TMP_DIR}/ask-git.txt" 'Git user\.name \(Enter to skip\)'
)

validate_manifests > /dev/null 2>&1 || fail "the manifests of the repository are not valid"

# The GitHub CLI release is installed only when its checksums file has a line for exactly
# this archive with the same sha256; otherwise the gh already there stays. A test HOME, and
# a curl that serves local files for the release URLs: nothing is downloaded or installed here.
real_gh="$(command -v gh 2> /dev/null || true)"
real_gh_sum="$([[ -z "$real_gh" ]] || cksum < "$real_gh")"
gh_fixture="${TEST_TMP_DIR}/gh-release"
gh_home="${TEST_TMP_DIR}/gh-home"
mkdir -p "${gh_fixture}/gh_2.99.0_linux_amd64/bin" "$gh_home"
printf '#!/bin/sh\necho "gh version 2.99.0 (2030-01-01)"\n' > "${gh_fixture}/gh_2.99.0_linux_amd64/bin/gh"
chmod +x "${gh_fixture}/gh_2.99.0_linux_amd64/bin/gh"
tar -C "$gh_fixture" -czf "${gh_fixture}/gh_2.99.0_linux_amd64.tar.gz" gh_2.99.0_linux_amd64
gh_sha="$({ sha256sum "${gh_fixture}/gh_2.99.0_linux_amd64.tar.gz" 2> /dev/null ||
  shasum -a 256 "${gh_fixture}/gh_2.99.0_linux_amd64.tar.gz"; } | awk '{print $1}')"
[[ "$gh_sha" =~ ^[0-9a-f]{64}$ ]] || fail "no sha256 of the test archive"
other_sha="$(printf '%064d' 0)"
# install_gh <checksums file content>: the exit status of install_gh_ubuntu.
install_gh() (
  printf '%b' "$1" > "${gh_fixture}/gh_2.99.0_checksums.txt"
  HOME=$gh_home
  should_install_cmd() { true; }
  need_apt_package() { return 1; }
  detect_arch() { echo x86_64; }
  latest_github_version() { echo 2.99.0; }
  curl() {
    local url="" out=""
    while (($#)); do
      case "$1" in
        -o) out=$2; shift 2 ;;
        http*) url=$1; shift ;;
        *) shift ;;
      esac
    done
    printf '%s\n' "$url" >> "${TEST_TMP_DIR}/gh-urls.txt"
    [[ "$url" == https://github.com/cli/cli/releases/download/v2.99.0/* && -f "${gh_fixture}/${url##*/}" ]] || return 22
    if [[ -n "$out" ]]; then cp "${gh_fixture}/${url##*/}" "$out"; else cat "${gh_fixture}/${url##*/}"; fi
  }
  install_gh_ubuntu
) >> "${TEST_TMP_DIR}/gh-install.txt" 2>&1
install_gh "${other_sha}  gh_2.99.0_linux_arm64.tar.gz\n${gh_sha}  gh_2.99.0_linux_amd64.tar.gz\n" ||
  fail "gh was not installed with a matching checksum: $(cat "${TEST_TMP_DIR}/gh-install.txt")"
[[ "$("${gh_home}/.local/bin/gh" --version)" == *2.99.0* ]] || fail "the gh release was not installed"
assert_contains "${TEST_TMP_DIR}/gh-urls.txt" '/v2\.99\.0/gh_2\.99\.0_checksums\.txt$'
assert_contains "${TEST_TMP_DIR}/gh-urls.txt" '/v2\.99\.0/gh_2\.99\.0_linux_amd64\.tar\.gz$'
printf '#!/bin/sh\necho "gh version 2.0.0 (2020-01-01)"\n' > "${gh_home}/.local/bin/gh"
cp "${gh_home}/.local/bin/gh" "${TEST_TMP_DIR}/gh-old"
if install_gh "${other_sha}  gh_2.99.0_linux_amd64.tar.gz\n"; then
  fail "gh was installed with a checksum that does not match"
fi
cmp -s "${gh_home}/.local/bin/gh" "${TEST_TMP_DIR}/gh-old" || fail "a bad checksum replaced the installed gh"
# The right sha256 for another file name does not count.
if install_gh "${gh_sha}  gh_2.99.0_linux_amd64.tar.gz.sbom\n${other_sha}  gh_2.99.0_linux_arm64.tar.gz\n"; then
  fail "gh was installed without a checksum line for its archive"
fi
cmp -s "${gh_home}/.local/bin/gh" "${TEST_TMP_DIR}/gh-old" || fail "a missing checksum replaced the installed gh"
[[ -z "$real_gh" || "$(cksum < "$real_gh")" == "$real_gh_sum" ]] || fail "the gh of this machine was changed"

echo "bootstrap smoke tests passed"
