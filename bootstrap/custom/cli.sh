#!/usr/bin/env bash

install_opencode_v2() {
  local root old_version=""
  need_cmd npm && need_cmd node || return 1
  root="$(npm root -g)" || return 1
  if [[ -f "${root}/opencode-ai/package.json" ]]; then
    old_version="$(node -p 'require(process.argv[1]).version' "${root}/opencode-ai/package.json")" || return 1
    [[ "$old_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]] || return 1
    # Both packages own the same command. Cache the rollback version first.
    npm cache add "opencode-ai@${old_version}" --registry="$NPM_OFFICIAL_REGISTRY" || return 1
    npm uninstall -g opencode-ai || return 1
  elif [[ $UPDATE_ONLY -eq 0 && -d "${root}/@opencode/cli" ]] && command_runs opencode --version; then
    return 0
  fi

  if install_npm_global_package @opencode/cli@latest "OpenCode V2" opencode --version; then
    return 0
  fi
  if [[ -n "$old_version" ]]; then
    print_warning "OpenCode V2 migration failed" "Restoring the previous npm package (${old_version})."
    npm uninstall -g @opencode/cli || return 1
    install_npm_global_package "opencode-ai@${old_version}" "OpenCode V1 rollback" opencode --version || return 1
  fi
  return 1
}

install_lark_cli() {
  need_cmd npx || return 1
  check_node_runtime || return 1
  if command_runs "${HOME}/.npm-global/bin/lark-cli" --version; then
    [[ $UPDATE_ONLY -eq 1 ]] || return 0
    if npm_package_is_current @larksuite/cli@latest; then
      echo "Lark CLI is already current."
      return 0
    fi
  fi
  # Non-interactive mode installs the CLI and skills without starting auth.
  npx --yes --registry="$NPM_OFFICIAL_REGISTRY" --allow-scripts=@larksuite/cli \
    @larksuite/cli@latest install </dev/null || return 1
  refresh_command_paths || return 1
  "${HOME}/.npm-global/bin/lark-cli" --version || return 1
  LARK_SKILLS_REFRESHED=1
}
