// What the sidebar shows of the repo settings (see repo-settings.mjs): the 📦 Repo part of the
// settings, the page of remembered mirrors, the page that shows how to make a mirror, and the repo
// rows of a proposal. Kept apart from sidebar.mjs, as retro-view.mjs is. See
// docs/repo-isolation-design.md 15.
import { spawn } from "node:child_process";
import { clean, widthOf, wrapText } from "./markdown.mjs";
import { LOW_SPACE, checkMirror, checkWorkspaceRoot, defaultWorkspaceRoot, freeSpace, looksLikeMirror, mirrorRecipe, previewWorkspace, workspaceRoot, workspaceState } from "./repo.mjs";
import { expandHome, forgetMirrors, oldBuildrootCache, readRepoSettings, rememberMirror, saveRepoSettings } from "./repo-settings.mjs";
import { ICONS, back, browse, button, cut, draw, edit, focusSettings, giving, heading, home, noteWidth, shortPath } from "./sidebar.mjs";

const GB = 2 ** 30;
const SOURCES = { env: "env", settings: "set", default: "default" };
const dim = (text, width, indent = "  ") => styled("dim", text, width, indent);
// A text that starts with an icon, such as "🔔 …", has its later lines under the words after it.
const styled = (style, text, width, indent = "  ") => {
  const icon = text.match(/^(\S+) /)?.[1];
  const hang = Object.values(ICONS).includes(icon) ? widthOf([["text", `${icon} `]]) : 0;
  return wrapText(text, noteWidth(width) - indent.length, hang).filter((line) => line.trim()).map((line) => ({ parts: [[style, `${indent}${line}`]] }));
};
const shorter = (part) => (part.short !== undefined ? [part[0], part.short, ...part.slice(2)] : part);

// A row with a name on the left and, on the right, where the value comes from and buttons that
// each do their own thing. They are parts, so the row is filled by hand. Narrow, the source goes
// first, then the buttons keep only their icons, then nothing is left between them: a button is
// never cut.
function itemRow(name, source, buttons, width, act) {
  const tail = (withSource, short, tight = false) => [
    ...(withSource && source ? [["text", " "], ["dim", source]] : []),
    ...buttons.flatMap((part, index) => [...(tight && index ? [] : [["text", " "]]), short ? shorter(part) : part]),
  ];
  const room = (parts) => width - widthOf([["text", `  ${name}`], ...parts]);
  const shown = [tail(true, false), tail(false, false), tail(false, true), tail(false, true, true)].find((parts) => room(parts) >= 0) ?? tail(false, true, true);
  return { parts: [["text", `  ${name}`], ["text", " ".repeat(Math.max(room(shown), 0))], ...shown], act };
}
// Buttons alone on a row, at its right.
const buttonRow = (buttons, width) => itemRow("", "", buttons, width);
const freeText = (free) => (free >= 2 ** 40 ? `${(free / 2 ** 40).toFixed(1)}T` : `${Math.floor(free / GB)}G`);

// A text put on the clipboard whole, as copyMessage in sidebar.mjs does: on the screen it is
// folded. copied is "ok" or "failed" for 2 seconds, for the button.
let copied = "";
function copy(text) {
  const child = spawn("tmux", ["load-buffer", "-w", "-"], { stdio: ["pipe", "ignore", "ignore"] });
  const done = (ok) => {
    copied = ok ? "ok" : "failed";
    draw();
    setTimeout(() => ((copied = ""), draw()), 2000);
  };
  child.on("error", () => done(false));
  child.on("exit", (code) => done(code === 0));
  child.stdin.on("error", () => {});
  child.stdin.end(text);
}
const copyButton = (act) => (copied === "ok" ? button("secondary", "Copied", { icon: ICONS.checked, act }) : copied ? button("secondary", "Copy failed", { icon: ICONS.error, act }) : button("secondary", "Copy", { icon: ICONS.copy, act }));

// What the last change in the 📦 Repo part did: [ok, text].
let status;

// The root of the team workspaces: typed, picked in the directory browser, or back to the default.
function saveWorkspaces(text, shown = text.trim()) {
  const { ok, path, note } = checkWorkspaceRoot(text, { create: true });
  if (ok) saveRepoSettings({ workspaces: shown }); // as written, with its ~
  status = ok ? [true, `已改成 ${home(path)}，以后新建的团队工作区放在这里`] : [false, `没改：${note}`];
}
async function editWorkspaces(row) {
  const { value, source } = readRepoSettings().workspaces;
  const text = await edit(source === "set" ? value : defaultWorkspaceRoot(), row);
  if (text === null) return; // the same, or empty: Reset goes back to the default
  saveWorkspaces(text);
  draw();
}
function browseWorkspaces() {
  const start = workspaceRoot().path;
  browse({
    name: "Repo workspace",
    title: `${ICONS.repo} Workspace root`,
    hint: "以后新建的团队工作区都放这里，已有的不动",
    free: true,
    global: true,
    check: (dir) => checkWorkspaceRoot(dir).note,
    get dir() {
      return start;
    },
    set dir(value) {
      saveWorkspaces(value, home(value));
    },
  });
}
function resetWorkspaces() {
  saveRepoSettings({ workspaces: undefined });
  status = [true, `已恢复默认 ${home(defaultWorkspaceRoot())}`];
}

// The page that shows how to make a mirror from an ordinary workspace; see mirrorRecipe in
// repo.mjs. It comes before every other page, so Back goes to the one it was opened from.
export let recipeFor = ""; // the workspace, while the page is open
const howToMirror = (ws) => button("secondary", "How to mirror", { act: () => (recipeFor = ws) });
export function buildRecipe(height, width) {
  const { commands, notes } = mirrorRecipe(recipeFor);
  const [first, ...rest] = notes;
  const rows = [
    { ...back, act: () => (recipeFor = "") },
    {},
    { ...heading(`${ICONS.mirror} How to mirror`, 0, [copyButton()]), rightAct: () => copy(`${commands.join("\n")}\n`) },
    {},
    ...dim(first, width),
    {},
    ...commands.flatMap((command) => styled("bold", command, width)),
    {},
    ...rest.flatMap((note) => dim(note, width)),
  ];
  return rows.slice(0, height);
}

// Mirrors: the directory browser for one manifest, which remembers the one chosen. An ordinary
// workspace is refused, with what to know about it and the way to make a mirror from it.
function browseMirror(url, manifest, start, chosen = () => {}) {
  browse({
    name: "Repo mirror",
    title: `${ICONS.mirror} Pick mirror`,
    hint: (dir) => [`以后用 ${manifest} 的团队都用它`, ...(checkMirror(dir, url).kind === "workspace" ? workspaceState(dir, url) : [])].join("。"),
    global: true,
    mark: (dir) => (looksLikeMirror(dir) ? ICONS.mirror : ""),
    check: (dir) => {
      const { ok, note } = checkMirror(dir, url);
      return ok ? "" : note;
    },
    action: (dir) => (checkMirror(dir, url).kind === "workspace" ? howToMirror(dir) : undefined),
    get dir() {
      return start;
    },
    set dir(value) {
      rememberMirror(url, value);
      chosen(value);
    },
  });
}
const lastPart = (url) => url.replace(/\/+$/, "").split(/[/:]/).pop() || url;
const remembered = () =>
  Object.entries(readRepoSettings().mirrors)
    .filter(([, { path }]) => path)
    .map(([url, { path }]) => ({ url, path, ...checkMirror(expandHome(path), url) }));

// The 📦 Repo part of the settings.
export function repoRows(width) {
  const { workspaces } = readRepoSettings();
  const { path, source, problem } = workspaceRoot();
  const env = source === "env";
  const buttons = env
    ? []
    : [
        button("secondary", "Browse", { icon: ICONS.dir, act: browseWorkspaces }),
        button("secondary", "Edit", { icon: ICONS.edit, act: editWorkspaces }),
        ...(workspaces.source === "set" ? [button("secondary", "Reset", { icon: ICONS.reset, act: resetWorkspaces })] : []),
      ];
  const free = problem ? null : freeSpace(path);
  const cacheEnv = ["BR2_DL_DIR", "BR2_CCACHE_DIR"].filter((name) => process.env[name]);
  const old = oldBuildrootCache();
  const mirrors = remembered();
  const bad = mirrors.filter(({ ok }) => !ok).length;
  const moveRows = () => {
    const act = () => copy(old.command);
    const shown = copyButton(act);
    const [first, ...more] = wrapText(`${ICONS.wait} 旧的 Buildroot 缓存还在 ${home(old.from)}，可以搬过来：`, Math.max(width - 3 - widthOf([shown]), 8)).filter(Boolean);
    return [{ parts: [["wait", `  ${first}`]], right: [["text", " "], shown], rightAct: act }, ...more.map((line) => ({ parts: [["wait", `  ${line}`]] })), ...dim(old.command, width)];
  };
  return [
    {},
    { parts: [["text", `  ${ICONS.repo} `], ["bold", "Repo"]], focus: "repo" },
    ...(status ? styled(status[0] ? "good" : "bad", `${status[0] ? ICONS.checked : ICONS.error} ${status[1]}`, width) : []),
    itemRow("Workspaces", SOURCES[source], buttons, width, env ? undefined : browseWorkspaces),
    { parts: [[problem ? "bad" : "text", `  ${shortPath(path, width - 2)}`]], act: env ? undefined : browseWorkspaces },
    ...(problem ? styled("bad", `${ICONS.error} ${problem}`, width) : []),
    ...(free === null ? [] : free < LOW_SPACE ? styled("wait", `${ICONS.wait} ${Math.floor(free / GB)} GB left`, width) : dim(`${freeText(free)} free`, width)),
    ...(env ? dim("由 AGENT_MSG_REPO_WORKSPACES 决定", width) : []),
    ...dim(cacheEnv.length ? `由 ${cacheEnv.join("、")} 决定` : "buildroot dl, ccache 也在这里", width),
    ...(old ? moveRows() : []),
    ...dim("只影响以后新建的团队工作区", width),
    {},
    {
      parts: [["text", "  Mirrors "], ["bold", String(mirrors.length)], ...(bad ? [["dim", " · "], ["bad", `${bad} bad`]] : [])],
      right: [["text", " "], button("secondary", "Open")],
      act: openMirrors,
      rightAct: openMirrors,
    },
  ];
}

// The page of remembered mirrors, from the settings.
export let mirrorsOpen = false;
function openMirrors() {
  mirrorsOpen = true;
}
export function buildMirrors(height, width) {
  const mirrors = remembered();
  const bad = mirrors.filter(({ ok }) => !ok);
  const rows = [
    { ...back, act: () => (mirrorsOpen = false) },
    {},
    { ...heading(`${ICONS.mirror} Mirrors`, mirrors.length, bad.length ? [button("secondary", "Clear bad")] : []), rightAct: () => bad.length && forgetMirrors(bad.map(({ url }) => url)) },
    {},
    ...(mirrors.length ? [] : dim("还没有记住的镜像：在组队申请页的 🪞 行选一个，就按 manifest 记住", width)),
    ...mirrors.flatMap(({ url, path, ok, note, kind }) => {
      const dir = expandHome(path);
      const clear = button("secondary", "Clear", { act: () => forgetMirrors([url]) });
      return [
        { parts: [["bold", `  ${cut(clean(lastPart(url)), width - 2)}`]] },
        { parts: [[ok ? "dim" : "bad", `  ${ok ? ICONS.checked : ICONS.error} ${shortPath(dir, Math.max(width - 5, 4))}`]] },
        ...(ok ? (note ? dim(note, width) : []) : styled("bad", kind === "workspace" ? "不是 --mirror 镜像" : note, width)),
        buttonRow(kind === "workspace" ? [howToMirror(dir), clear] : [button("secondary", "Change", { act: () => browseMirror(url, lastPart(url), dir) }), clear], width),
      ];
    }),
  ];
  return rows.slice(0, height);
}

// The repo rows of a proposal: whether the team gets a workspace of its own, where it would go,
// and the mirror it borrows from. Only the switch and Clear are for this proposal alone; a mirror
// that is picked is remembered for the manifest. draft.mirror is the chosen one, "" for none.
export function repoProposalRows({ workspace, worktree, shared, there = [], isolate }, draft, width) {
  if (worktree) return wrapText(`${ICONS.repo} Repo workspace ${clean(worktree.split("‖")[2])}`, width - 2, 3).map((text) => ({ parts: [["on", `  ${text}`]] }));
  if (there.length) return [];
  if (workspace.problem) {
    draft.isolate = false;
    return wrapText(`${ICONS.error} 读不出 repo 工作区：${clean(workspace.problem)}`, width - 2, 3).map((text) => ({ parts: [["bad", `  ${text}`]] }));
  }
  // On the first draw a team of its own is the default, unless the leader asked for none;
  // after that only the user's clicks change it.
  if (!draft.repoDefault) {
    draft.repoDefault = true;
    if (isolate !== false) draft.isolate = true;
  }
  const { url, manifest } = workspace;
  // The mirror remembered for this manifest, if it is still good; a bad one is shown, not used.
  const saved = expandHome(readRepoSettings().mirrors[url]?.path ?? "");
  if (draft.mirror === undefined) draft.mirror = saved && checkMirror(saved, url).ok ? saved : "";
  const toggle = () => (draft.isolate = !draft.isolate);
  const rows = [
    { parts: [["text", `  ${ICONS.repo} `], giving([draft.isolate ? "on" : "text", "Repo workspace"], 3, "Repo")], right: [["text", " "], button(draft.isolate ? "on" : "off", draft.isolate ? "on" : "off", { icon: draft.isolate ? ICONS.on : ICONS.off })], act: toggle, rightAct: toggle },
  ];
  draft.badMirror = false;
  if (!draft.isolate) return [...rows, ...dim(`团队和领导共用这个目录。${shared ? "别的团队也在这个工作区里，建议隔离。" : ""}`, width, "     ").map((row) => ({ ...row, act: toggle }))];
  // Where the workspace would go; worked out on every draw, it makes nothing. The root is
  // changed only in the settings: a click goes there, and Back comes back here.
  const { path, free, problem } = previewWorkspace(workspace.root, draft.team);
  const where = () => focusSettings("repo");
  const place = problem
    ? styled("bad", `${ICONS.error} 工作区根目录不能用：${clean(problem)}，在 Settings 里改`, width).map((row) => ({ ...row, act: where }))
    : [
        { parts: [["dim", `  ${ICONS.dir} ${shortPath(path, Math.max(width - widthOf([["text", `  ${ICONS.dir} `]]), 4))}`]], act: where },
        ...(free !== null && free < LOW_SPACE ? styled("wait", `${ICONS.wait} 只剩 ${Math.floor(free / GB)} GB，Buildroot 的输出可能放不下`, width) : []),
      ];
  const { mirror } = draft;
  const pick = () => browseMirror(url, manifest, mirror || expandHome(readRepoSettings().last) || workspace.root, (value) => (draft.mirror = value));
  // The chosen mirror; or the remembered one that is no longer good, so that the user sees why.
  const shown = mirror || (saved && draft.mirror === "" && !draft.cleared ? saved : "");
  let lines;
  if (shown) {
    const { ok, note, kind } = checkMirror(shown, url);
    draft.badMirror = Boolean(mirror) && !ok;
    const clearAct = () => ((draft.mirror = ""), (draft.cleared = true)); // this time only
    const clear = button("secondary", "Clear");
    const label = `  ${ICONS.mirror} `;
    const room = Math.max(width - widthOf([["text", label], ["text", " "], clear]), 4);
    lines = [
      { parts: [["text", label], [ok ? "text" : "bad", shortPath(shown, room)]], right: [["text", " "], clear], act: pick, rightAct: clearAct },
      ...(ok ? (note ? dim(note, width) : []) : styled("bad", `${ICONS.error} ${note}`, width)),
      ...(!ok && kind === "workspace" ? [buttonRow([howToMirror(shown)], width)] : []),
    ];
  } else {
    lines = [
      { parts: [["text", `  ${ICONS.mirror} `], ["dim", "none"]], right: [["text", " "], button("secondary", "Pick")], act: pick, rightAct: pick },
      ...styled("wait", `${ICONS.wait} 会从服务器完整下载，更慢、更占空间`, width),
    ];
  }
  return [...rows, ...place, ...lines];
}
