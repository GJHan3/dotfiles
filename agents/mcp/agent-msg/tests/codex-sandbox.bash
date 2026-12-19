# Expected command line for an auto Codex pane. Keep this independent of codexSandboxArgs().
expected_codex_sandbox() {
  printf '%s ' '-c default_permissions="agent-msg"' '-c permissions.agent-msg.extends=":workspace"' '-c permissions.agent-msg.network.enabled=true'
  printf -- '-c permissions.agent-msg.filesystem={"%s/.ssh"="none","%s/.config/gh"="none","%s/.git-credentials"="none","%s/.config/git/credentials"="none"}' "$1" "$1" "$1" "$1"
}

expect_no_codex_sandbox() {
  [[ -n "$2" ]] || fail "missing arguments for $1"
  [[ "$2" != *default_permissions* && "$2" != *permissions.agent-msg.* ]] || fail "$1 got the auto Codex sandbox: $2"
}
