# Expected command line for an auto Codex pane. Keep this independent of codexSandboxArgs().
expected_codex_sandbox() {
  local file hidden=
  for file in .ssh .config/gh .git-credentials .config/git/credentials \
              .codex/auth.json .claude .claude.json .zsh.secrets .netrc; do
    hidden+="${hidden:+,}\"$1/$file\"=\"none\""
  done
  printf '%s ' '-c default_permissions="agent-msg"' '-c permissions.agent-msg.extends=":workspace"' '-c permissions.agent-msg.network.enabled=true'
  printf -- '-c permissions.agent-msg.filesystem={%s} ' "$hidden"
  printf '%s' '-c shell_environment_policy.exclude=["CLAUDE_CODE_MESSAGING_TOKEN","*TOKEN*","*SECRET*","*KEY*"]'
}

expect_no_codex_sandbox() {
  [[ -n "$2" ]] || fail "missing arguments for $1"
  [[ "$2" != *default_permissions* && "$2" != *permissions.agent-msg.* && "$2" != *shell_environment_policy.exclude* ]] ||
    fail "$1 got the auto Codex sandbox: $2"
}
