// Google repo workspaces: a team can work in a repo workspace of its own, made from the manifest
// of the leader's workspace and a mirror that the user downloaded. team.mjs makes it in the
// background, and the sidebar shows how far it is. Nothing here runs when it is imported, because
// the sidebar imports it too. See docs/repo-isolation-design.md.
import { execFile, execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { accessSync, appendFileSync, constants, copyFileSync, existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, readlinkSync, realpathSync, renameSync, rmSync, statfsSync, statSync, writeFileSync } from "node:fs";
import { cpus, homedir } from "node:os";
import { basename, delimiter, dirname, isAbsolute, join, relative, resolve } from "node:path";
import { file, readJson } from "./common.mjs";
import { readRepoSettings } from "./repo-settings.mjs";

// The fourth field of "@team_worktree" for a repo workspace; a git work tree has none.
export const KIND = "repo";
export const workspaceSpec = (root, path, branch) => [root, path, branch, KIND].join("‖");

// A team name as a directory and a branch name; the same for git work trees.
export const teamSlug = (team) => team.replace(/[^\p{L}\p{N}._-]+/gu, "-").replace(/\.{2,}/g, ".").replace(/^[-.]+|[-.]+$/g, "").replace(/\.lock$/, "") || "team";

const isDirectory = (path) => Boolean(statSync(path, { throwIfNoEntry: false })?.isDirectory());

// The repo workspace that a directory is in: the nearest one above that has .repo/manifests.git,
// with symbolic links resolved, or "" when there is none.
export function findWorkspace(dir) {
  let here;
  try {
    here = realpathSync(dir);
  } catch {
    return "";
  }
  for (;;) {
    if (isDirectory(join(here, ".repo/manifests.git"))) return here;
    const up = dirname(here);
    if (up === here) return "";
    here = up;
  }
}

const gitConfig = (path, key) =>
  new Promise((resolve) => execFile("git", ["config", "--file", path, "--get", key], { timeout: 10000 }, (error, stdout) => resolve(error ? "" : stdout.trim())));
const gitConfigSync = (path, key) => {
  try {
    return execFileSync("git", ["config", "--file", path, "--get", key], { timeout: 5000, stdio: ["ignore", "pipe", "ignore"], encoding: "utf8" }).trim();
  } catch {
    return "";
  }
};

// The manifest file that a workspace uses: .repo/manifest.xml includes it, or, made by an older
// repo, is a link to it.
function manifestName(root) {
  const path = join(root, ".repo/manifest.xml");
  if (lstatSync(path, { throwIfNoEntry: false })?.isSymbolicLink()) return relative(join(root, ".repo/manifests"), resolve(dirname(path), readlinkSync(path)));
  const text = readFileSync(path, "utf8");
  return text.match(/<include\s+name="([^"]+)"/)?.[1] ?? "";
}

// What the team needs to make the same workspace: { root, url, branch, manifest, groups,
// localManifests, problem }. It never throws; problem tells what could not be read.
export async function readWorkspace(root) {
  const workspace = { root, url: "", branch: "", manifest: "", groups: "", localManifests: [], problem: "" };
  try {
    const config = join(root, ".repo/manifests.git/config");
    workspace.url = await gitConfig(config, "remote.origin.url");
    workspace.branch = (await gitConfig(config, "branch.default.merge")).replace(/^refs\/heads\//, "");
    workspace.groups = await gitConfig(config, "manifest.groups");
    workspace.manifest = manifestName(root);
    const locals = join(root, ".repo/local_manifests");
    workspace.localManifests = isDirectory(locals) ? readdirSync(locals).filter((name) => name.endsWith(".xml")).sort() : [];
    if (!workspace.url) workspace.problem = "manifest 仓库没有 remote.origin.url";
    else if (!workspace.branch) workspace.problem = "manifest 仓库没有 branch.default.merge（不是按分支 repo init 的）";
    else if (!workspace.manifest) workspace.problem = ".repo/manifest.xml 里找不到用的是哪个 manifest";
  } catch (error) {
    workspace.problem = String(error.message).split("\n")[0].slice(0, 200);
  }
  return workspace;
}

// Whether there is a project, a *.git directory outside .repo, at most three levels down.
function hasProject(dir, depth = 1) {
  let entries;
  try {
    entries = readdirSync(dir, { withFileTypes: true });
  } catch {
    return false;
  }
  const dirs = entries.filter((entry) => entry.isDirectory() && !entry.name.startsWith(".")); // .repo, and the .git of a checkout
  if (dirs.some(({ name }) => name.endsWith(".git"))) return true;
  return depth < 3 && dirs.some(({ name }) => hasProject(join(dir, name), depth + 1));
}

// Whether a directory is a mirror made by "repo init --mirror" that was synced: { ok, note, kind }.
// kind is "mirror", "workspace" for an ordinary repo workspace (also --worktree, partial or
// depth: none of them is taken), or "none"; with "workspace" the sidebar shows how to make a
// mirror from it. Quick enough to call whenever the sidebar draws. url is the manifest of the
// leader's workspace.
const checked = new Map(); // "dir url" -> { time, result }
const CHECK_MS = 5000;
export function checkMirror(dir, url) {
  const key = `${dir}\n${url}`;
  const cached = checked.get(key);
  if (cached && Date.now() - cached.time < CHECK_MS) return cached.result;
  const config = join(dir, ".repo/manifests.git/config");
  let result;
  if (!isDirectory(dir) || !existsSync(config)) result = { ok: false, note: "不是 repo 镜像", kind: "none" };
  else if (gitConfigSync(config, "repo.mirror") !== "true") result = { ok: false, note: "这是普通 repo 工作区，不能当镜像", kind: "workspace" };
  else if (!hasProject(dir)) result = { ok: false, note: "镜像里还没有项目，请先 repo sync", kind: "mirror" };
  else {
    const other = gitConfigSync(config, "remote.origin.url");
    result = { ok: true, note: url && other && other !== url ? `镜像的 manifest 是 ${other}，和领导工作区的不同：只有同名项目能借用` : "", kind: "mirror" };
  }
  checked.set(key, { time: Date.now(), result });
  return result;
}

// Whether a directory looks like a mirror, for a mark in the directory browser: only stat and
// readdir, no git. An ordinary workspace has .repo/projects. checkMirror still decides.
export function looksLikeMirror(dir) {
  return isDirectory(join(dir, ".repo/manifests.git")) && !isDirectory(join(dir, ".repo/projects")) && hasProject(dir);
}

// The value of a key in a git config file, read as text, for files that must not run anything.
function configValue(path, section, key) {
  let text = "";
  try {
    text = readFileSync(path, "utf8");
  } catch {
    return "";
  }
  let inside = false;
  for (const line of text.split("\n")) {
    const head = line.match(/^\s*\[\s*([^\]]+?)\s*\]/);
    if (head) inside = head[1].replace(/\s+"/, ".").replace(/"$/, "").toLowerCase() === section.toLowerCase();
    const pair = inside && !head && line.match(/^\s*([\w-]+)\s*=\s*(.*?)\s*$/);
    if (pair && pair[1].toLowerCase() === key.toLowerCase()) return pair[2].replace(/^"(.*)"$/, "$1");
  }
  return "";
}
const sq = (text) => `'${text.replace(/'/g, `'\\''`)}'`;

// How to make a --mirror mirror from an ordinary workspace: { commands, notes }, for the sidebar
// to show and copy; nothing runs them. Read from the files of ws only. It borrows the objects of
// ws and then copies them (--dissociate), so the mirror does not depend on ws afterwards; a
// partial or shallow workspace has nothing to lend. See docs/repo-isolation-design.md 15.5.
export function mirrorRecipe(ws) {
  const config = join(ws, ".repo/manifests.git/config");
  const url = configValue(config, "remote.origin", "url");
  const branch = configValue(config, "branch.default", "merge").replace(/^refs\/heads\//, "");
  const groups = configValue(config, "manifest", "groups");
  const manifestFile = join(ws, ".repo/manifest.xml");
  let manifest = "";
  try {
    manifest = lstatSync(manifestFile).isSymbolicLink() ? basename(readlinkSync(manifestFile)) : (readFileSync(manifestFile, "utf8").match(/<include\s+name="([^"]+)"/)?.[1] ?? "");
  } catch {}
  const thin = Boolean(configValue(config, "repo", "partialclone") === "true" || configValue(config, "repo", "depth"));
  const usual = !groups || groups === "default" || /^default,platform-\w+$/.test(groups);
  const missing = [["-u", url, "<url>"], ["-b", branch, "<branch>"], ["-m", manifest, "<file>"]].filter(([, value]) => !value);
  const value = (text, placeholder) => (text ? sq(text) : placeholder);
  const target = join(homedir(), "mirror", basename(ws));
  const init = ["repo init --mirror", `-u ${value(url, "<url>")}`, `-b ${value(branch, "<branch>")}`, `-m ${value(manifest, "<file>")}`, ...(usual ? [] : [`-g ${sq(groups)}`]), ...(thin ? [] : [`--reference=${sq(ws)}`, "--dissociate"])];
  return {
    commands: [`mkdir -p ${sq(target)} && cd ${sq(target)}`, init.join(" "), "repo sync -j8"],
    notes: [
      thin
        ? "这个工作区是 partial/浅克隆，借不到对象，镜像要从服务器完整下载。"
        : "用这个工作区建一个 --mirror 镜像：对象从本地借，只从服务器补缺的；--dissociate 让镜像拷成自己的，之后原工作区怎么 gc 都不影响它。",
      `目录 ~/mirror/${basename(ws)} 只是建议，可以改。`,
      ...(usual ? [] : ["-g 和这个工作区一样，下载最少；去掉 -g 可以建全量镜像，但要从服务器多下载。"]),
      ...missing.map(([flag]) => `${flag} 这一项读不到，请自己填。`),
      `以后在镜像里定期 repo sync；建好后回申请页点 Pick 选它。${thin ? "" : "repo 太旧（没有 --dissociate）时先升级 repo。"}`,
    ],
  };
}

const GIT_LOCK = /^(index|HEAD|config|packed-refs|shallow|FETCH_HEAD|ORIG_HEAD)\.lock$|^\.lock$/;
// What to know about a workspace before making a mirror from it: notes, maybe none.
export function workspaceState(ws, url = "") {
  const config = join(ws, ".repo/manifests.git/config");
  const notes = [];
  if (configValue(config, "repo", "partialclone") === "true" || configValue(config, "repo", "depth")) notes.push("这个工作区是 partial/浅克隆，建镜像时借到的对象少，更多要从服务器下载");
  // Only the tops of .repo/repo, .repo/manifests.git and the git directories of the projects, and
  // only the locks git takes: repo's own source has files such as run_tests.uv.lock.
  const locked = (dir) => {
    try {
      return readdirSync(dir).some((name) => GIT_LOCK.test(name));
    } catch {
      return false;
    }
  };
  const projects = [".repo/project-objects", ".repo/projects", ".repo/worktrees"].flatMap((top) => {
    const found = [];
    const walk = (dir, depth) => {
      let entries = [];
      try {
        entries = readdirSync(dir, { withFileTypes: true });
      } catch {}
      for (const entry of entries) {
        if (!entry.isDirectory() || found.length >= 500) continue;
        if (entry.name.endsWith(".git")) found.push(join(dir, entry.name));
        else if (depth < 3) walk(join(dir, entry.name), depth + 1);
      }
    };
    walk(join(ws, top), 1);
    return found;
  });
  if ([join(ws, ".repo/repo"), join(ws, ".repo/manifests.git"), ...projects].some(locked)) notes.push("这个工作区可能正在 sync，等它结束再建镜像");
  const other = configValue(config, "remote.origin", "url");
  if (url && other && other !== url) notes.push("manifest 地址和领导的不同，建出的镜像只有同名项目能借");
  return notes;
}

// Where the team workspaces go: AGENT_MSG_REPO_WORKSPACES, else repo.workspaces in the settings
// (team.json, see repo-settings.mjs), else <state>/workspaces. Only new workspaces go there: a team keeps its path in
// @team_worktree. The variable counts only where team.mjs and the sidebar run, in tmux.
export const REPO_WORKSPACES_ENV = "AGENT_MSG_REPO_WORKSPACES";
const lowSpace = Number(process.env.AGENT_MSG_LOW_SPACE); // for tests: a positive whole number of bytes
export const LOW_SPACE = Number.isInteger(lowSpace) && lowSpace > 0 ? lowSpace : 20 * 2 ** 30; // bytes
const listFile = () => file("repo-workspaces.list"); // every team workspace made here, one a line
const expand = (input) => (input === "~" ? homedir() : input.startsWith("~/") ? join(homedir(), input.slice(2)) : input);
// The nearest directory at or above path that exists.
function existing(path) {
  while (!existsSync(path) && dirname(path) !== path) path = dirname(path);
  return path;
}
const realOr = (path) => {
  try {
    return realpathSync(path);
  } catch {
    return path;
  }
};

// Whether input can hold the team workspaces: { ok, path, note }, with ~ expanded in path and the
// reason in note. With create, makes the directory as the settings page saves it; otherwise only
// the nearest directory that exists has to be writable.
export function checkWorkspaceRoot(input, { create = false } = {}) {
  const text = String(input ?? "").trim();
  const no = (note, path = "") => ({ ok: false, path, note });
  if (!text) return no("没有写路径");
  if (/[\x00-\x1f\x7f]/.test(text)) return no("路径里不能有控制字符"); // it goes into members' commands
  if (!isAbsolute(expand(text))) return no("要写绝对路径，或以 ~/ 开头");
  const path = resolve(expand(text));
  const above = existing(path);
  const real = join(realOr(above), relative(above, path));
  if (real === "/") return no("不能是根目录 /", path);
  if (real === realOr(homedir())) return no("不能是主目录本身", path);
  // Not inside a git repository or a repo workspace: their tools would see the team workspaces.
  for (let dir = realOr(above); ; dir = dirname(dir)) {
    // A .git file (a linked work tree) or a .git folder with a HEAD; an empty .git is no repository.
    if (statSync(join(dir, ".git"), { throwIfNoEntry: false })?.isFile() || existsSync(join(dir, ".git/HEAD"))) return no(`在 git 仓库 ${dir} 里面`, path);
    if (isDirectory(join(dir, ".repo"))) return no(`在 repo 工作区 ${dir} 里面`, path);
    if (dirname(dir) === dir) break;
  }
  if (above === path && !isDirectory(path)) return no("不是目录", path);
  if (above !== path && !isDirectory(above)) return no(`${above} 不是目录`, path);
  if (above !== path && create) {
    try {
      mkdirSync(path, { recursive: true, mode: 0o700 });
    } catch (error) {
      return no(`建不了：${error.code || error.message}`, path);
    }
  }
  const writable = above !== path && create ? path : above;
  try {
    accessSync(writable, constants.W_OK);
  } catch {
    return no(writable === path ? "没有写权限" : `${writable} 没有写权限`, path);
  }
  return { ok: true, path, note: "" };
}

export const defaultWorkspaceRoot = () => file("workspaces");

// The root that new team workspaces go in: { path, source, problem }. A root that cannot be used
// is not replaced by the default: the user chose where hundreds of GB of build output go.
export function workspaceRoot() {
  const { value: input, source: from } = readRepoSettings().workspaces;
  const source = { env: "env", set: "settings", default: "default" }[from];
  if (from === "default") return { path: defaultWorkspaceRoot(), source, problem: "" };
  const { path, note } = checkWorkspaceRoot(input);
  return { path: path || input, source, problem: note };
}

// The directory of one leader's workspace in a root, and the name of a team's workspace in it
// that is free, or "" when none is.
const leaderDir = (root) => `${basename(root)}-${createHash("sha1").update(root).digest("hex").slice(0, 8)}`;
const names = (team) => Array.from({ length: 99 }, (_, index) => (index ? `${teamSlug(team)}-${index + 1}` : teamSlug(team)));

// Where the workspace of a team would go if it were approved now: { path, free, problem }, with
// the free bytes where it would go, or null. Makes nothing.
export function previewWorkspace(leaderRoot, team) {
  const { path: root, problem } = workspaceRoot();
  const base = join(root, leaderDir(leaderRoot));
  const name = names(team).find((name) => !existsSync(join(base, name)) && !existsSync(join(base, `${name}.sync.log`))) ?? names(team)[0];
  const path = join(base, name);
  return { path, free: freeSpace(path), problem };
}

// The free bytes on the file system that dir would be on, or null.
export function freeSpace(dir) {
  try {
    const { bavail, bsize } = statfsSync(existing(resolve(dir)));
    return Number(bavail) * Number(bsize);
  } catch {
    return null;
  }
}

// Every team workspace made here (real paths), see workspacePath.
export function recordedWorkspaces() {
  let text = "";
  try {
    text = readFileSync(listFile(), "utf8");
  } catch {}
  return [...new Set(text.split("\n").filter(Boolean))];
}

// The team workspaces of one leader's workspace that are there: in the root now in use, in the
// default one, and in the list.
export function leaderWorkspaces(leaderRoot) {
  const dir = leaderDir(leaderRoot);
  const found = [workspaceRoot().path, file("workspaces")].flatMap((root) => {
    const base = join(root, dir);
    try {
      return readdirSync(base, { withFileTypes: true }).filter((entry) => entry.isDirectory()).map((entry) => realOr(join(base, entry.name)));
    } catch {
      return [];
    }
  });
  const listed = recordedWorkspaces().filter((path) => basename(dirname(path)) === dir && isDirectory(path));
  return [...new Set([...found, ...listed])];
}

// Where the workspace of a team goes: { path, branch }. Makes its empty directory, so that two
// teams approved at once never get the same one, and adds it to the list.
export function workspacePath(root, team) {
  const { path: top, problem } = workspaceRoot();
  if (problem) throw new Error(`工作区根目录 ${top} 不能用：${problem}`);
  const base = join(top, leaderDir(root));
  mkdirSync(base, { recursive: true, mode: 0o700 });
  for (const name of names(team)) {
    const path = join(base, name);
    if (existsSync(`${path}.sync.log`)) continue;
    try {
      mkdirSync(path);
    } catch (error) {
      if (error.code === "EEXIST") continue;
      throw error;
    }
    try {
      mkdirSync(dirname(listFile()), { recursive: true, mode: 0o700 });
      appendFileSync(listFile(), `${realpathSync(path)}\n`); // one write: two teams at once both stay
    } catch (error) {
      rmSync(path, { recursive: true, force: true });
      throw error;
    }
    return { path, branch: `team/${name}` };
  }
  throw new Error("too many workspaces with this name");
}

// The repo command: the one on the PATH, or else the launcher in the leader's workspace.
function repoCommand(root) {
  for (const dir of (process.env.PATH ?? "").split(delimiter).filter(Boolean)) {
    try {
      accessSync(join(dir, "repo"), constants.X_OK);
      return join(dir, "repo");
    } catch {}
  }
  const own = join(root, ".repo/repo/repo");
  return existsSync(own) ? own : "";
}

// The current branch of the leader's copy of repo, or its commit. A launcher that is not in that
// copy looks for "stable", which a clone of it does not have.
function repoRevision(dir) {
  for (const args of [["symbolic-ref", "--short", "HEAD"], ["rev-parse", "HEAD"]]) {
    try {
      return execFileSync("git", ["-C", dir, ...args], { timeout: 5000, stdio: ["ignore", "pipe", "ignore"], encoding: "utf8" }).trim();
    } catch {}
  }
  return "";
}

// The lines that tell why a command failed: those with error or fatal, or else the last ones.
function reason(output) {
  const lines = output.split(/[\r\n]+/).map((line) => line.trim()).filter((line) => line && !/will not be able to verify|verification of repo code/.test(line));
  const errors = lines.filter((line) => /error|fatal|failed/i.test(line));
  return (errors.length ? errors.slice(-3) : lines.slice(-3)).join(" ").slice(0, 300);
}

// repo writes its progress only to a terminal, not to the log. So it is read from the log when it
// is there, and else counted: the projects that are checked out, of those in the manifest.
const PERCENT = /(\d+)% \((\d+)\/(\d+)\)/g;

// repo init, the local manifests, repo sync and repo start, with all output in log. Calls
// onProgress({ step, progress }) at most once a second; rejects with a short reason.
export async function syncWorkspace(job, onProgress = () => {}) {
  try {
    await sync(job, onProgress);
  } catch (error) {
    // Also when it failed before repo ran, such as without a repo command: the log is never empty.
    try {
      appendFileSync(job.log, `\n同步失败：${error.message}\n`);
    } catch {}
    throw error;
  }
}

async function sync({ workspace, path, branch, mirror, log }, onProgress) {
  const { root, url, branch: manifestBranch, manifest, groups, localManifests = [] } = workspace;
  const repo = repoCommand(root);
  if (!repo) throw new Error("没有 repo 命令：PATH 上没有 repo，领导工作区里也没有 .repo/repo/repo");
  mkdirSync(path, { recursive: true });
  const env = { ...process.env, GIT_TERMINAL_PROMPT: "0" };
  let last = 0;
  const report = (step, progress = "") => {
    if (Date.now() - last < 1000) return;
    last = Date.now();
    onProgress({ step, progress });
  };
  const run = (step, args, count) =>
    new Promise((resolve, reject) => {
      appendFileSync(log, `\n$ repo ${args.join(" ")}\n`);
      last = 0;
      report(step);
      const child = spawn(repo, args, { cwd: path, env, stdio: ["ignore", "pipe", "pipe"] });
      let output = "";
      let seen = "";
      const take = (chunk) => {
        const text = chunk.toString();
        appendFileSync(log, text);
        output = (output + text).slice(-20000);
        const found = [...text.matchAll(PERCENT)].pop();
        if (found) seen = `${found[1]}% (${found[2]}/${found[3]})`;
      };
      child.stdout.on("data", take);
      child.stderr.on("data", take);
      const timer = setInterval(() => report(step, seen || count?.() || ""), 1000);
      child.on("error", (error) => {
        clearInterval(timer);
        reject(new Error(`repo ${step} 没能运行：${error.message}`));
      });
      child.on("close", (code, signal) => {
        clearInterval(timer);
        if (code === 0) resolve();
        else reject(new Error(`repo ${step} 失败${signal ? `（${signal}）` : ""}：${reason(output) || `退出码 ${code}`}`));
      });
    });

  const own = join(root, ".repo/repo");
  const tool = isDirectory(own) ? ["--repo-url", own, "--no-repo-verify", ...(repoRevision(own) ? ["--repo-rev", repoRevision(own)] : [])] : [];
  await run("init", ["init", "-u", url, "-b", manifestBranch, "-m", manifest, ...(groups ? ["-g", groups] : []), ...(mirror ? [`--reference=${mirror}`] : []), ...tool]);

  if (localManifests.length) {
    const to = join(path, ".repo/local_manifests");
    mkdirSync(to, { recursive: true });
    for (const name of localManifests) copyFileSync(join(root, ".repo/local_manifests", name), join(to, name));
    appendFileSync(log, `\n本地 manifest：${localManifests.join(" ")}\n`);
  }

  // The projects in the manifest, to count those that are checked out.
  // Without them there is only no progress.
  let projects = [];
  appendFileSync(log, "\n$ repo list -p --all\n");
  await new Promise((done) =>
    execFile(repo, ["list", "-p", "--all"], { cwd: path, env, timeout: 60000 }, (error, stdout, stderr) => {
      appendFileSync(log, error ? `${stderr || error.message}\n（读不出项目列表，同步时没有进度）\n` : stdout);
      done((projects = error ? [] : stdout.split("\n").filter(Boolean)));
    }),
  );
  const count = () => {
    if (!projects.length) return "";
    const done = projects.filter((project) => existsSync(join(path, project, ".git"))).length;
    return `${Math.floor((100 * done) / projects.length)}% (${done}/${projects.length})`;
  };
  const jobs = Math.min(8, Math.max(2, cpus().length));
  await run("sync", ["sync", "-c", "--no-tags", "--no-clone-bundle", "--fail-fast", `-j${jobs}`], count);
  await run("start", ["start", branch, "--all"]);
}

// A workspace being made, one file each in <state>/sync: see "job" in docs/repo-isolation-design.md.
export const jobFile = (id) => file(`sync/${id}.json`);
const ID = /^[\w-]+$/; // ids come from randomUUID; nothing else may name a file
export function writeJob(job) {
  if (!ID.test(job.id)) throw new Error("bad job id");
  mkdirSync(file("sync"), { recursive: true, mode: 0o700 });
  const path = jobFile(job.id);
  // One temporary file per process: two writers would otherwise rename each other's file away
  // (ENOENT); with it the last writer wins.
  const tmp = `${path}.${process.pid}.tmp`;
  writeFileSync(tmp, JSON.stringify({ ...job, updated: Date.now() }), { mode: 0o600 });
  renameSync(tmp, path);
}
export function loadJob(id) {
  return ID.test(id) ? readJson(jobFile(id), null) : null;
}
export function removeJob(id) {
  if (ID.test(id)) rmSync(jobFile(id), { force: true });
}

export const alive = (pid) => {
  if (!pid) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === "EPERM";
  }
};

// The jobs of one tmux server, for the sidebar. A job whose process is gone counts as failed; one
// without a process yet is starting, for a few seconds.
const STARTING_MS = 5000;
const stale = ({ status, pid, started }) => ["syncing", "opening"].includes(status) && (pid ? !alive(pid) : Date.now() - started > STARTING_MS);
export function loadJobs(tmux) {
  let names;
  try {
    names = readdirSync(file("sync")).filter((name) => name.endsWith(".json"));
  } catch {
    return [];
  }
  return names
    .map((name) => readJson(file(`sync/${name}`), null))
    .filter((job) => job?.id && job.tmux === tmux)
    .map((job) => (stale(job) ? { ...job, status: "failed", error: "同步进程已中断" } : job))
    .sort((a, b) => a.started - b.started);
}
