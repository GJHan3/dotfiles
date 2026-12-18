// The repo settings, all in one object "repo" of the settings file (team.json, see common.mjs):
// where team workspaces go, the mirror remembered for each manifest, and what to do without one.
// Older versions kept the mirrors in repoMirrors and repoMirror: they are read, never removed, so
// that other machines with an older version still find them. See docs/repo-isolation-design.md 15.
import { mkdirSync, readdirSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { file, readSettings, settingsFile } from "./common.mjs";
import { REPO_WORKSPACES_ENV, workspaceRoot } from "./repo.mjs";

const object = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : {});
const text = (value) => (typeof value === "string" ? value.trim() : "");
export const expandHome = (path) => (path === "~" ? homedir() : path.startsWith("~/") ? join(homedir(), path.slice(2)) : path);
export const NO_MIRROR = ["none", "leader"];

// { repo, workspaces, mirrors, last, noMirror }: repo is the object to save, with the old mirrors
// merged in; the others are what counts now, each setting as { value, source } with source env,
// set or default. A mirror of "" is one the user cleared: it hides an old key of the same manifest.
export function readRepoSettings() {
  const all = readSettings();
  const saved = object(all.repo);
  const mirrors = {};
  for (const [url, path] of Object.entries(object(all.repoMirrors))) if (typeof path === "string") mirrors[url] = { path };
  for (const [url, entry] of Object.entries(object(saved.mirrors))) {
    if (typeof object(entry).path === "string") mirrors[url] = { path: entry.path, ...(text(entry.kind) ? { kind: entry.kind } : {}) };
  }
  const last = typeof saved.last === "string" ? saved.last : typeof all.repoMirror === "string" ? all.repoMirror : "";
  const env = text(process.env[REPO_WORKSPACES_ENV]);
  const workspaces = env ? { value: env, source: "env" } : text(saved.workspaces) ? { value: text(saved.workspaces), source: "set" } : { value: file("workspaces"), source: "default" };
  const noMirror = NO_MIRROR.includes(saved.noMirror) ? { value: saved.noMirror, source: "set" } : { value: "none", source: "default" };
  return { repo: { ...saved, mirrors, last }, workspaces, mirrors, last, noMirror };
}

// Replaces only "repo" in the settings file; a key set to undefined goes back to its default.
export function saveRepoSettings(change) {
  const all = readSettings();
  const repo = { ...readRepoSettings().repo, ...change };
  mkdirSync(dirname(settingsFile), { recursive: true });
  writeFileSync(`${settingsFile}.tmp`, JSON.stringify({ ...all, repo }));
  renameSync(`${settingsFile}.tmp`, settingsFile);
}

// The mirror remembered for a manifest, as the user wrote it, or "".
export const mirrorFor = (url) => readRepoSettings().mirrors[url]?.path ?? "";
export function rememberMirror(url, path, kind) {
  const { mirrors } = readRepoSettings();
  saveRepoSettings({ mirrors: { ...mirrors, [url]: { path, ...(kind ? { kind } : {}) } }, last: path });
}
// A cleared one stays as "", so that an old key does not bring it back.
export function forgetMirrors(urls) {
  const { mirrors } = readRepoSettings();
  saveRepoSettings({ mirrors: { ...mirrors, ...Object.fromEntries(urls.map((url) => [url, { path: "" }])) } });
}

// Buildroot's downloads and ccache, shared by all teams: in the root of the team workspaces as it
// is when a member starts, or the default one when that cannot be used, for it is only a cache.
// BR2_DL_DIR and BR2_CCACHE_DIR in the member's environment come first.
export function buildrootDirs() {
  const { path, problem } = workspaceRoot();
  const root = problem ? file("workspaces") : path;
  return { dl: join(root, "buildroot/dl"), ccache: join(root, "buildroot/ccache") };
}
const escaped = (path) => path.replace(/["\\$`]/g, "\\$&"); // inside double quotes
export function buildrootEnv() {
  const { dl, ccache } = buildrootDirs();
  return `export BR2_DL_DIR="\${BR2_DL_DIR:-${escaped(dl)}}" BR2_CCACHE_DIR="\${BR2_CCACHE_DIR:-${escaped(ccache)}}"; mkdir -p "$BR2_DL_DIR" "$BR2_CCACHE_DIR";`;
}

// The old shared caches, ${XDG_CACHE_HOME:-~/.cache}/buildroot/{dl,ccache}, that are not empty
// while the new ones are: [{ name, from, to }]. Nothing moves them; the settings show how.
export function oldBuildrootCaches() {
  const old = join(process.env.XDG_CACHE_HOME || join(homedir(), ".cache"), "buildroot");
  const dirs = buildrootDirs();
  const empty = (dir) => {
    try {
      return !readdirSync(dir).length;
    } catch {
      return true;
    }
  };
  return ["dl", "ccache"].filter((name) => !empty(join(old, name)) && empty(dirs[name]) && join(old, name) !== dirs[name]).map((name) => ({ name, from: join(old, name), to: dirs[name] }));
}
