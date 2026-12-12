#!/usr/bin/env bash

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
