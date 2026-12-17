// Google repo workspaces: a team can work in a repo workspace of its own, made from the manifest
// of the leader's workspace and a mirror that the user downloaded. team.mjs makes it in the
// background, and the sidebar shows how far it is. Nothing here runs when it is imported, because
// the sidebar imports it too. See docs/design.md.
import { file } from "./common.mjs";

// The fourth field of "@team_worktree" for a repo workspace; a git work tree has none.
export const KIND = "repo";
export const workspaceSpec = (root, path, branch) => [root, path, branch, KIND].join("‖");

// The repo workspace that a directory is in: the nearest one above that has .repo/manifests.git,
// with symbolic links resolved, or "" when there is none.
export function findWorkspace(dir) {
  throw new Error("not implemented");
}

// What the team needs to make the same workspace: { root, url, branch, manifest, groups,
// localManifests, problem }. It never throws; problem tells what could not be read.
export async function readWorkspace(root) {
  throw new Error("not implemented");
}

// Whether a directory is a mirror made by "repo init --mirror": { ok, note }. Quick enough to call
// whenever the sidebar draws. url is the manifest of the leader's workspace.
export function checkMirror(dir, url) {
  throw new Error("not implemented");
}

// Where the workspace of a team goes, in the state directory: { path, branch }. Makes nothing.
export function workspacePath(root, team) {
  throw new Error("not implemented");
}

// repo init, the local manifests, repo sync and repo start, with all output in log. Calls
// onProgress({ step, progress }) at most once a second; rejects with a short reason.
export async function syncWorkspace({ workspace, path, branch, mirror, log }, onProgress) {
  throw new Error("not implemented");
}

// A workspace being made, one file each in <state>/sync: see "job" in docs/design.md.
export const jobFile = (id) => file(`sync/${id}.json`);
export function writeJob(job) {
  throw new Error("not implemented");
}
export function loadJob(id) {
  throw new Error("not implemented");
}
export function removeJob(id) {
  throw new Error("not implemented");
}
// The jobs of one tmux server, for the sidebar. A job whose process is gone counts as failed.
export function loadJobs(tmux) {
  throw new Error("not implemented");
}

// Put before the command of a member in a repo workspace. The user's own values, from the shell
// files, win; it is a fixed text, so nothing from outside ends up in the command.
export const BUILDROOT_ENV =
  'export BR2_DL_DIR="${BR2_DL_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/buildroot/dl}" BR2_CCACHE_DIR="${BR2_CCACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/buildroot/ccache}"; mkdir -p "$BR2_DL_DIR" "$BR2_CCACHE_DIR";';
