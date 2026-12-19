// The commit tool of the MCP server: Codex keeps the .git directory read-only in its sandbox, so a
// member of a team that commits there needs an approval each time. Codex starts the MCP server
// outside of the sandbox, with all the rights of the user, so this module is the only thing that
// stands between a member and the repository: it commits the files that are listed, to the branch
// of the caller's own team, and nothing else. No push, merge, rebase, amend, reset, author, or
// other branch. See "任务 #1457" in docs/delivery-design.md.
//
//   node commit.mjs <pane>    stdin: {"files": [...], "message": "..."}
//
// agent-msg.sh finds the pane from the processes (find_ancestor_pane), never from the caller.
// Exits 0 with "Committed <short> on <branch>" and the stat, or 1 with "NOT COMMITTED: <why>",
// and then has changed nothing: when git add or git commit fails, the index entries of the files are put back as they were. Git runs without a shell, its arguments in an array.
import { execFile } from "node:child_process";
import { existsSync, lstatSync, readdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { dirname, isAbsolute, join, posix, resolve } from "node:path";

const TREE = "‖"; // as in team.mjs: "<repository>‖<work tree>‖<branch>", and "repo" for a repo workspace
const KIND = "repo"; // KIND in repo.mjs
const MAX_FILES = 200;
const MAX_MESSAGE = 10000;
const IN_PROGRESS = ["MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"];

class Refusal extends Error {}
const refuse = (why) => {
  throw new Refusal(why);
};

// Without the variables that change what git does, such as GIT_DIR or GIT_INDEX_FILE; and with
// pathspecs taken literally, so that no name in the list is a pattern or a magic word.
const gitEnv = () => {
  const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_")));
  return { ...env, GIT_LITERAL_PATHSPECS: "1", GIT_TERMINAL_PROMPT: "0" };
};
const git = (cwd, args, input) =>
  new Promise((done) => {
    const child = execFile("git", args, { cwd, env: gitEnv(), maxBuffer: 16 * 1024 * 1024, timeout: 120000 }, (error, stdout, stderr) =>
      done({ code: error ? (typeof error.code === "number" ? error.code : 1) : 0, stdout, stderr }),
    );
    child.stdin.on("error", () => {});
    child.stdin.end(input ?? "");
  });
// Git for the work tree, with the admin directory that the repository keeps for it, never the .git
// file of the work tree: the sandbox may let the member change that file, and point it at a git
// directory of its own, whose config could run commands (core.fsmonitor, hooks) out here.
const gitAt = ({ top, admin }) => (args, input) => git(top, [`--git-dir=${admin}`, `--work-tree=${top}`, ...args], input);
const gitOk = async (run, args, why) => {
  const result = await run(args);
  if (result.code) refuse(`${why}：${(result.stderr || result.stdout).trim().split("\n")[0]}`);
  return result.stdout;
};
const tmux = (args) => new Promise((done) => execFile("tmux", args, { timeout: 10000 }, (error, stdout) => done(error ? "" : stdout.replace(/\n$/, ""))));
const inside = (path, root) => path === root || path.startsWith(`${root}/`);
const isDirectory = (path) => Boolean(path && statSync(path, { throwIfNoEntry: false })?.isDirectory());

// The admin directory of the work tree at top: the one in <common>/worktrees/ whose gitdir names
// top/.git. Only what the repository says, which the sandbox cannot write.
function adminOf(root, top) {
  if (!root || !isAbsolute(root) || !isDirectory(root)) refuse(`团队记录的仓库不在了：${root || "（没有记录）"}`);
  const dot = join(root, ".git");
  if (!isDirectory(dot)) refuse(`团队记录的仓库 ${root} 没有 .git 目录`);
  const common = realpathSync(dot);
  const own = join(top, ".git");
  const real = (path) => {
    try {
      return realpathSync(path);
    } catch {
      return "";
    }
  };
  let admin = "";
  for (const name of existsSync(join(common, "worktrees")) ? readdirSync(join(common, "worktrees")) : []) {
    const dir = join(common, "worktrees", name);
    let named;
    try {
      named = readFileSync(join(dir, "gitdir"), "utf8").trim();
    } catch {
      continue;
    }
    if (named && real(resolve(dir, named)) === own) admin = realpathSync(dir);
  }
  if (!admin) refuse(`仓库 ${root} 里找不到这个工作区（${top}）的记录`);
  // The .git file of the work tree must still lead there, as a plain file.
  const stat = lstatSync(own, { throwIfNoEntry: false });
  let points = "";
  if (stat?.isFile()) points = readFileSync(own, "utf8").match(/^gitdir: (.+)$/m)?.[1]?.trim() ?? "";
  if (!points || real(resolve(top, points)) !== admin) refuse("工作区的 .git 被改过，不再指向仓库里的记录，先由人检查");
  return admin;
}

// 1. The team's own work tree of the pane, a git one, not a repo workspace.
async function workTree(pane) {
  if (!/^%\d+$/.test(pane ?? "")) refuse("调用者的 pane 不对");
  const spec = await tmux(["display-message", "-p", "-t", pane, "#{@team_worktree}"]);
  if (!spec) refuse("你不在有独立 git 工作区的团队里（pane 没有 @team_worktree），commit 只能提交到团队自己的分支");
  const [root, path, branch, kind] = spec.split(TREE);
  if (kind === KIND) refuse("repo 工作区（多个项目）还不支持 commit 工具，请按原来的方式提交");
  if (!path || !isAbsolute(path) || !isDirectory(path)) refuse(`团队工作区不在了：${path || "（没有记录）"}`);
  if (!branch) refuse("团队工作区没有记录分支");
  const top = realpathSync(path);
  const admin = adminOf(root, top);
  const run = gitAt({ top, admin });
  const shown = (await gitOk(run, ["rev-parse", "--show-toplevel"], "这不是 git 工作区")).trim();
  if (realpathSync(shown) !== top) refuse(`团队工作区 ${top} 不是 git 工作区的顶层（git 说是 ${shown}）`);
  return { top, branch, run };
}

// 2. On the branch of the team, which is a team branch.
async function checkBranch(run, branch) {
  const head = await run(["symbolic-ref", "-q", "HEAD"]);
  if (head.code) refuse("HEAD 不在任何分支上（detached HEAD）");
  const ref = head.stdout.trim();
  if (ref !== `refs/heads/${branch}`) refuse(`当前分支 ${ref.replace(/^refs\/heads\//, "")} 不是团队记录的分支 ${branch}`);
  if (!ref.startsWith("refs/heads/team/")) refuse(`分支 ${branch} 不是团队分支（team/…）`);
}

// 3. Nothing half done: a merge, rebase, cherry-pick or revert, or files with conflicts.
async function checkNothingInProgress(top, run) {
  for (const name of IN_PROGRESS) {
    const path = (await gitOk(run, ["rev-parse", "--git-path", name], "读不出 git 目录")).trim();
    if (existsSync(resolve(top, path))) refuse(`有进行中的 git 操作（${name}），先由人处理完`);
  }
  const conflicts = (await gitOk(run, ["diff", "--name-only", "--diff-filter=U", "-z"], "读不出冲突文件")).split("\0").filter(Boolean);
  if (conflicts.length) refuse(`有冲突没解决的文件：${conflicts.join("、")}`);
}

// 4. Each file: a plain path in the work tree, with changes, not in .git and not through a link
// that leads outside of it. Returns the normalized paths.
async function checkFiles(top, run, files) {
  if (!Array.isArray(files) || !files.length) refuse("files 要列出至少一个文件");
  if (files.length > MAX_FILES) refuse(`files 最多 ${MAX_FILES} 个`);
  const paths = [];
  for (const file of files) {
    const shown = JSON.stringify(file);
    if (typeof file !== "string" || !file) refuse(`文件名必须是非空字符串：${shown}`);
    if (file.startsWith("/") || file.startsWith("-") || file.startsWith(":")) refuse(`文件名不能以 /、- 或 : 开头：${shown}`);
    if (/[*?[\0\\]/.test(file)) refuse(`文件名不能含 * ? [ \\ 或空字符：${shown}`);
    if (file.split("/").includes("..")) refuse(`文件名不能含 ..：${shown}`);
    // Git on macOS (core.precomposeunicode) gives names back composed (NFC); one written decomposed
    // would not match them in checks 4 and 5, nor when the index is put back.
    if (process.platform === "darwin" && file !== file.normalize("NFC")) refuse(`文件名要用组合形式（NFC）：${shown}`);
    const path = posix.normalize(file).replace(/\/+$/, "");
    const parts = path.split("/");
    if (!path || path === "." || parts.includes("..") || parts.includes(".")) refuse(`文件名不对：${shown}`);
    if (parts.some((part) => part.toLowerCase() === ".git")) refuse(`不能提交 .git 里的东西：${shown}`);
    // The nearest folder that exists, as the file may have been deleted; the last part itself is not followed.
    let parent = dirname(join(top, path));
    while (!existsSync(parent) && inside(parent, top) && parent !== top) parent = dirname(parent);
    const real = realpathSync(parent);
    if (!inside(real, top)) refuse(`${shown} 所在的目录经符号链接指向了工作区外（${real}）`);
    if (lstatSync(join(top, path), { throwIfNoEntry: false })?.isDirectory()) refuse(`${shown} 是目录，请列出其中的文件`);
    const status = await gitOk(run, ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", path], "读不出文件状态");
    if (!status) refuse(`${shown} 没有改动`);
    if (!paths.includes(path)) paths.push(path);
  }
  return paths;
}

// 5. Nothing staged that is not in the list: someone else may have added it.
async function checkStaged(run, paths) {
  const staged = (await gitOk(run, ["diff", "--cached", "--name-only", "-z"], "读不出暂存区")).split("\0").filter(Boolean);
  const others = staged.filter((path) => !paths.includes(path));
  if (others.length) refuse(`暂存区里有别人加的文件，不在 files 里：${others.join("、")}`);
}

// 6. Hooks that the member could have written: core.hooksPath inside the work tree. The usual
// hooks are in .git, which the sandbox cannot write, and run as with git commit.
async function checkHooks(top, run) {
  const result = await run(["config", "--get", "core.hooksPath"]);
  const value = result.code ? "" : result.stdout.trim();
  if (!value) return;
  const expanded = value.startsWith("~/") ? join(process.env.HOME ?? "", value.slice(2)) : value;
  let path = resolve(top, expanded);
  while (!existsSync(path) && path !== dirname(path)) path = dirname(path);
  const real = realpathSync(path);
  if (inside(real, top)) refuse(`core.hooksPath（${value}）指向团队工作区里，成员能改那里的 hook，所以不代为提交`);
}

// 7. The message, as it is; the caller writes its own sign-off lines.
function checkMessage(message) {
  if (typeof message !== "string" || !message.trim()) refuse("message 不能为空");
  if (message.length > MAX_MESSAGE) refuse(`message 最多 ${MAX_MESSAGE} 个字符`);
  if (message.includes("\0")) refuse("message 不能含空字符");
}

// Returns a function that writes the index entries of paths back as they are now.
async function indexKeeper(run, paths) {
  const listed = await gitOk(run, ["ls-files", "-s", "-z", "--", ...paths], "读不出暂存区的条目");
  // An object name of zeros as long as HEAD's (40 for SHA-1, 64 for SHA-256): rev-parse
  // --show-object-format would need git 2.25 or later.
  const none = "0".repeat((await gitOk(run, ["rev-parse", "--verify", "HEAD"], "读不出 HEAD")).trim().length);
  const entries = new Map(); // path -> "<mode> <object> <stage>\t<path>", stage 0, as check 3 allows no conflicts
  for (const record of listed.split("\0").filter(Boolean)) entries.set(record.slice(record.indexOf("\t") + 1), record);
  const info = paths.map((path) => entries.get(path) ?? `0 ${none}\t${path}`);
  return () => run(["update-index", "-z", "--index-info"], `${info.join("\0")}\0`);
}

async function commit(pane, { files, message } = {}) {
  const { top, branch, run } = await workTree(pane);
  await checkBranch(run, branch);
  await checkNothingInProgress(top, run);
  const paths = await checkFiles(top, run, files);
  await checkStaged(run, paths);
  await checkHooks(top, run);
  checkMessage(message);
  // What the index holds for these paths now, written back as it was when git add or git commit
  // fails: the caller may have staged a version that is neither in HEAD nor in the work tree, which
  // git restore --staged would lose. Paths that were not in the index are removed again (mode 0).
  // Entries for other paths are not touched.
  const unstage = await indexKeeper(run, paths);
  const added = await run(["add", "--", ...paths]);
  if (added.code) {
    await unstage();
    refuse(`git add 失败：\n${`${added.stdout}${added.stderr}`.trim()}`);
  }
  const made = await run(["commit", "-F", "-", "--no-edit", "--", ...paths], message);
  if (made.code) {
    const restored = await unstage();
    refuse(`git commit 失败${restored.code ? `（暂存区没能还原：${restored.stderr.trim()}）` : "，暂存区已还原成调用前的样子"}：\n${`${made.stdout}${made.stderr}`.trim()}`);
  }
  const short = (await run(["rev-parse", "--short", "HEAD"])).stdout.trim();
  const stat = (await run(["show", "--stat", "--format=%h %s%n%an <%ae>", "HEAD"])).stdout.trim();
  return `Committed ${short} on ${branch}\n${stat}`;
}

const input = (() => {
  try {
    return JSON.parse(readFileSync(0, "utf8") || "{}");
  } catch {
    return null;
  }
})();
(input && typeof input === "object" ? commit(process.argv[2], input) : Promise.reject(new Refusal("输入不是 JSON：{files, message}")))
  .then((text) => {
    console.log(text);
  })
  .catch((error) => {
    console.error(`NOT COMMITTED: ${error instanceof Refusal ? error.message : `出错了：${error.message}`}`);
    process.exit(1);
  });
