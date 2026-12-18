// The integration team: a team that verifies the branches of the isolated teams, test-merges
// them in a temporary branch, and tells the leader whether they can be merged. agent-msg proposes
// it once, with the first isolated team of a leader, and registers each branch with it when the
// lead of an isolated team reports to its leader. The user still approves it, and merges.
// Nothing here runs when it is imported. See docs/integration-design.md.
// SKELETON by the architect: the signatures and the shapes are the design; implement the bodies.

export const INTEGRATION_TEAM = "集成验证";
export const INTEGRATION_LEAD = "集成负责人"; // expert, the architect and lead of the team
export const INTEGRATION_CHECKER = "验证员"; // expert, runs the checks

/** @typedef {{
 *   kind: "git" | "repo",
 *   team: string, teamId: string,
 *   root: string,     // git: the leader's repository; repo: the leader's repo workspace
 *   path: string,     // the team's work tree or repo workspace
 *   project: string,  // repo: path of the project in the workspace; git: ""
 *   branch: string, commit: string,
 *   base: string,     // what it is merged into: main for git, the manifest revision for repo
 *   dirty: boolean,
 * }} WorkItem */

// The key of a leader in integration.json: its @leader_id, or "<server>|<pane>".
export async function leaderKey(server, leader) {
  throw new Error("not implemented");
}

// Which expert is the architect of a new team called so.
export const architectFor = (team) => (team === INTEGRATION_TEAM ? INTEGRATION_LEAD : "架构");

// The integration team of a leader: { open: { pane, name } } when it is open, { paused: true }
// when it is paused, or {}.
export async function findIntegrationTeam(leader, key) {
  throw new Error("not implemented");
}

// After an isolated team was opened: propose the integration team once for this leader, as a
// companion proposal. Returns a sentence for the leader, or "".
export async function offerIntegration({ server, leader, from, dir, team, isolated }) {
  throw new Error("not implemented");
}

// What a team has to be merged. A repo workspace gives none yet: see §7 of the design.
/** @returns {Promise<WorkItem[]>} */
export async function itemsOf({ teamId, team, spec }) {
  throw new Error("not implemented");
}

// Everything that waits to be merged in a repository: the teams with a work tree there, open or
// paused, whose branch has commits that the base has not; never the integration team.
/** @returns {Promise<WorkItem[]>} */
export async function pendingItems(root, kind) {
  throw new Error("not implemented");
}

// The lead of a team replied to its leader. Register the branch with the integration team, or
// remind the leader, once for each commit. Returns what was done: registered, reminded, paused,
// single, repo-todo, or skipped.
export async function onTeamDone({ server, pane, report, tell }) {
  throw new Error("not implemented");
}
