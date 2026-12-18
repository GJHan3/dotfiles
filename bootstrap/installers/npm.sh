#!/usr/bin/env bash

# Without npm there is nothing to set up here; each npm CLI that is selected then reports its own
# failure (install_npm_global_package). A failure here is reported and bootstrap goes on.
ensure_npm_user_prefix() {
  need_cmd npm || return 0

  if ! mkdir -p "${HOME}/.npm-global"; then
    (( NPM_PREFIX_FAILED == 1 )) && return 0 # reported once
    NPM_PREFIX_FAILED=1
    record_install_failure "npm prefix" "could not create ${HOME}/.npm-global"
    print_warning "npm prefix not set" "Check that ${HOME} is writable (ls -ld ${HOME}); npm CLIs cannot be installed under ~/.npm-global until then."
    return 0
  fi
  if ! npm config get prefix 2>/dev/null | grep -qxF "${HOME}/.npm-global" &&
    ! npm config set prefix "${HOME}/.npm-global" --location=user 2>/dev/null; then
    # This run still uses it (NPM_CONFIG_PREFIX), but npm i -g in a new shell would not.
    print_warning "npm prefix not saved" "Save it by hand: npm config set prefix ~/.npm-global --location=user"
  fi
  export NPM_CONFIG_PREFIX="${HOME}/.npm-global"

  prepend_path_if_dir "${HOME}/.npm-global/bin"
}

check_node_runtime() {
  local node_version node_major
  if ! need_cmd node; then
    print_warning "Node.js missing" "npm-based CLI installs require Node.js ${NODE_MIN_MAJOR}+."
    return 1
  fi

  node_version="$(node -v 2>/dev/null || true)"
  node_major=${node_version#v}
  node_major=${node_major%%.*}
  if [[ ! "$node_major" =~ ^[0-9]+$ ]] || (( node_major < NODE_MIN_MAJOR )); then
    print_warning "Node.js version is below bootstrap minimum" "Detected ${node_version:-unknown}; current npm tooling requires Node.js ${NODE_MIN_MAJOR}.x or newer."
    return 1
  fi
}

npm_package_name() {
  case "$1" in
    @*/*@*) printf '%s\n' "${1%@*}" ;;
    @*/*) printf '%s\n' "$1" ;;
    *@*) printf '%s\n' "${1%@*}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# True only when the package under ~/.npm-global matches the version the
# registry resolves for this spec. Any lookup failure means "not current".
npm_package_is_current() {
  local package=$1 package_json installed latest
  package_json="${HOME}/.npm-global/lib/node_modules/$(npm_package_name "$package")/package.json"
  [[ -f "$package_json" ]] || return 1
  installed="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).version' "$package_json" 2>/dev/null)" || return 1
  latest="$(npm view "$package" version --registry="$NPM_OFFICIAL_REGISTRY" 2>/dev/null)" || return 1
  [[ -n "$latest" && "$installed" == "$latest" ]]
}

run_npm_global_install() {
  local package=$1 registry=$2 package_name
  package_name="$(npm_package_name "$package")"

  # npm 12 blocks dependency lifecycle scripts unless each package is allowed.
  # Restrict permission to the manifest package being installed instead of
  # enabling arbitrary global install scripts in user configuration.
  npm i -g "$package" \
    --include=optional \
    --omit=dev \
    --allow-scripts="$package_name" \
    --registry="$registry"
}

install_npm_global_package() {
  local package=$1 label=$2 command=$3 health=${4:-} registry installed_cmd
  local -a health_args=()

  ensure_npm_user_prefix
  [[ -d "${HOME}/.npm-global" ]] || return 1 # reported by ensure_npm_user_prefix
  refresh_command_paths || return 1
  if ! need_cmd npm; then
    echo "Skipping ${label} install: npm is not available." >&2
    return 1
  fi
  check_node_runtime || return 1
  [[ -z "$health" ]] || read -r -a health_args <<<"$health"

  installed_cmd="${HOME}/.npm-global/bin/${command}"
  if command_runs "$installed_cmd" "${health_args[@]}" && npm_package_is_current "$package"; then
    printf '%s is already current.\n' "$label"
    return 0
  fi

  for registry in "$NPM_OFFICIAL_REGISTRY" "$NPM_MIRROR_REGISTRY"; do
    if run_npm_global_install "$package" "$registry"; then
      refresh_command_paths
      if [[ -x "$installed_cmd" ]] && "$installed_cmd" "${health_args[@]}" >/dev/null 2>&1; then
        return 0
      fi
      print_warning "${label} health check failed" "npm install succeeded from ${registry}, but ${installed_cmd} still does not run. Trying the next registry."
    fi
  done

  echo "Failed to install ${label} with npm." >&2
  return 1
}

command_runs_health() {
  local command=$1 health=$2
  local -a health_args=()
  [[ -z "$health" ]] || read -r -a health_args <<<"$health"
  need_cmd "$command" && "$command" "${health_args[@]}" >/dev/null 2>&1
}

install_npm_manifest_row() {
  local name=$1 kind=$2 package=$3 command=$4 health=$5 platform=$6 label=$7 fallback=$8
  [[ "$kind" == npm ]] || return 0
  tool_selected "$name" || return 0
  platform_matches "$platform" || return 0

  # Homebrew and NodeSource ship their own npm, so only the copy managed under
  # ~/.npm-global counts as installed here.
  if [[ "$name" == npm ]]; then
    if [[ $UPDATE_ONLY -eq 0 ]] && command_runs_health "${HOME}/.npm-global/bin/npm" "$health"; then
      return 0
    fi
  elif command_runs_health "$command" "$health"; then
    [[ $UPDATE_ONLY -eq 0 ]] && return 0
  elif need_cmd "$command"; then
    print_warning "${label} needs reinstall" "The command exists but failed its health check, so bootstrap will reinstall ${package} under ~/.npm-global."
  fi

  if install_npm_global_package "$package" "$label" "$command" "$health"; then
    return 0
  fi
  if [[ -n "$fallback" ]]; then
    print_warning "${label} fallback" "The primary package did not pass its health check, so bootstrap will try ${fallback}."
    if install_npm_global_package "$fallback" "$label" "$command" "$health"; then
      return 0
    fi
  fi
  echo "Continuing without ${label}." >&2
  record_install_failure "$name" "npm package installation or health check failed"
  return 0
}

install_manifest_npm_tools() {
  for_each_manifest_tool install_npm_manifest_row
}

# The skills CLI locks each skill to the Git tree hash of its folder. Compare
# those with the upstream tree; any lookup failure means "not current".
lark_skills_are_current() {
  local tree
  need_cmd node || return 1
  tree="$(fetch_github_api "https://api.github.com/repos/larksuite/cli/git/trees/HEAD:skills")" || return 1
  printf '%s' "$tree" | node -e '
    const fs = require("fs");
    const dir = process.argv[1];
    const locked = JSON.parse(fs.readFileSync(dir + "/.skill-lock.json", "utf8")).skills;
    const upstream = JSON.parse(fs.readFileSync(0, "utf8")).tree.filter((entry) => entry.type === "tree");
    const current = upstream.length > 0 && upstream.every(({ path, sha }) =>
      locked[path] && locked[path].skillFolderHash === sha && fs.existsSync(`${dir}/skills/${path}/SKILL.md`));
    process.exit(current ? 0 : 1);
  ' "${HOME}/.agents" 2>/dev/null
}

install_lark_skills() {
  tool_selected lark-skills || return 0
  if [[ -f "${HOME}/.agents/skills/lark-shared/SKILL.md" ]]; then
    # The Lark CLI installer already refreshes these skills when it runs.
    [[ $UPDATE_ONLY -eq 1 && $LARK_SKILLS_REFRESHED -eq 0 ]] || return 0
    if lark_skills_are_current; then
      echo "Lark skills are already current."
      return 0
    fi
  fi
  if ! need_cmd npx; then
    echo "Skipping Lark skills install: npx is not available." >&2
    record_install_failure lark-skills "npx is not available"
    return 0
  fi
  if ! npx -y skills add larksuite/cli -g -y; then
    echo "Skipping Lark skills install: npx skills add failed." >&2
    record_install_failure lark-skills "npx skills add failed"
  fi
}
