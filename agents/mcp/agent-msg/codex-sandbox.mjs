// What a Codex team member with "auto" access may do in its sandbox, besides its work tree: the
// tests drive tmux on private sockets, and the Linux sandbox of Codex closes Unix sockets together
// with the network. Without this, Codex asks to run each such command outside the sandbox, and in
// auto mode a model then reviews that request, which can take half an hour ("Reviewing approval
// request"). So the members get a permission profile of their own, "agent-msg": the workspace
// profile of Codex with the network on, and the credentials and tokens hidden. The .git
// directory stays read-only, so a commit still goes through the review. Given on the command line
// only: nothing in ~/.codex changes. See docs/codex-sandbox-notes.md and "任务 #1414" in
// docs/delivery-design.md.
import { homedir } from "node:os";
import { join } from "node:path";

const PROFILE = "agent-msg";
// What could be read and sent out with the network on: the keys and tokens of git, gh, Codex and
// Claude, and the user's secrets. Hidden even when it does not exist yet. Only auth.json of
// ~/.codex: the sandbox runs its helper from ~/.codex/tmp, and fails when all of it is hidden.
const CREDENTIALS = [".ssh", ".config/gh", ".git-credentials", ".config/git/credentials", ".codex/auth.json", ".claude", ".claude.json", ".zsh.secrets", ".netrc"];
// Variables that the commands of the sandbox do not get: tokens, secrets and keys by their names,
// case ignored. None of agent-msg's own (AGENT_MSG_*) has such a name.
const HIDDEN_VARIABLES = ["CLAUDE_CODE_MESSAGING_TOKEN", "*TOKEN*", "*SECRET*", "*KEY*"];

// The arguments for "codex", one argv item each. JSON writes a path the way a TOML basic string needs it.
export function codexSandboxArgs() {
  const hidden = CREDENTIALS.map((path) => `${JSON.stringify(join(homedir(), path))}="none"`).join(",");
  return [
    "-c", `default_permissions="${PROFILE}"`,
    "-c", `permissions.${PROFILE}.extends=":workspace"`,
    "-c", `permissions.${PROFILE}.network.enabled=true`,
    "-c", `permissions.${PROFILE}.filesystem={${hidden}}`,
    "-c", `shell_environment_policy.exclude=${JSON.stringify(HIDDEN_VARIABLES)}`,
  ];
}
