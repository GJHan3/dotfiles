// Confirmation boxes of team members, such as "Hooks need review" or "Trust this folder?": the
// member waits for them and does nothing else, while its leader does not know. The daemon looks
// for them (watchPrompts) and tells the leader; with the user's consent the leader may answer
// one (answer, through "agent-msg answer-prompt"). The user chooses in team.json "prompts":
//   notify  the leader is told and asks the user (the default)
//   low     the leader may also answer low risks: trusting the team's own work tree, and hooks
//           whose very content is trusted already
//   all     the leader may answer any of them
// Every answer is written to prompt-answers.jsonl and shown to the user.

import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { appendFileSync, readFileSync, realpathSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson, script, sleep, SYSTEM_SENDER } from "./common.mjs";
import { expertCodexHome, hookHash } from "./experts.mjs";

export const PROMPT_TICK_MS = 3000; // looking for new boxes
const PROMPT_CHECK_MS = 500; // whether the boxes are still there
export const PROMPT_WAIT_MS = 5000; // how long a box must stay before the leader is told
export const LEVELS = ["notify", "low", "all"];
const DIALOG_LINES = 12;
const settingsFile = () => join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "agent-msg/team.json");
export const promptLevel = () => {
  const level = readJson(settingsFile(), {}).prompts;
  return LEVELS.includes(level) ? level : "notify";
};

// Runs tmux on the server that a $TMUX value names.
const tmuxAt = (server) => (...args) =>
  new Promise((resolve, reject) => {
    const env = { ...process.env, TMUX: server };
    delete env.TMUX_PANE;
    execFile("tmux", args, { env, timeout: 10000 }, (error, stdout) => (error ? reject(error) : resolve(stdout.replace(/\n$/, ""))));
  });

// --- what a screen shows ---

const NUMBERED = /^ *(❯|›|>) [0-9]+\. /m; // as screen_asks in agent-msg.sh
const OPTION = /^( *)(❯|›|>)? *([0-9]+)\. (.*)$/;
const MARKED = /^( *)❯ (\S.*)$/;

// The box that a screen shows, or null: { text, id, options: [{ number, text }], selected }. The id
// is of the box on that pane: the same box on two members has two.
// A numbered menu with one option marked, or Claude's menu without numbers: a line that starts
// with ❯ and the footer "enter to confirm" (❯ alone is also Claude's input box).
export function findPrompt(screen, pane = "") {
  const lines = String(screen).split("\n").map((line) => line.trimEnd());
  let options = [];
  let selected = -1;
  let last = -1;
  if (NUMBERED.test(lines.join("\n"))) {
    const at = lines.findLastIndex((line) => /^ *(❯|›|>) [0-9]+\. /.test(line));
    let [first, end] = [at, at];
    while (first > 0 && OPTION.test(lines[first - 1])) first--;
    while (end < lines.length - 1 && OPTION.test(lines[end + 1])) end++;
    for (let i = first; i <= end; i++) {
      const [, , mark, number, text] = lines[i].match(OPTION);
      if (mark) selected = options.length;
      options.push({ number: Number(number), text: text.trim() });
    }
    last = end;
  } else if (lines.some((line) => /^ *enter to confirm/i.test(line)) && lines.some((line) => MARKED.test(line))) {
    const at = lines.findLastIndex((line) => MARKED.test(line));
    const indent = lines[at].match(MARKED)[1];
    const same = (line) => line !== undefined && line.startsWith(indent) && /^(❯|  ) ?\S/.test(line.slice(indent.length)) && !/^ {3}/.test(line.slice(indent.length));
    let [first, end] = [at, at];
    while (first > 0 && same(lines[first - 1]) && lines[first - 1].trim()) first--;
    while (end < lines.length - 1 && same(lines[end + 1]) && lines[end + 1].trim()) end++;
    for (let i = first; i <= end; i++) {
      if (i === at) selected = options.length;
      options.push({ number: options.length + 1, text: lines[i].replace(/^ *(❯ )?/, "").trim() });
    }
    last = end;
    if (!lines.slice(last + 1, last + 4).some((line) => /^ *enter to confirm/i.test(line))) return null; // the footer of the box
  } else return null;
  // The box: what is shown up to its footer, without empty lines.
  const footer = lines.findIndex((line, i) => i > last && i <= last + 3 && /enter|esc/i.test(line));
  const shown = lines.slice(0, (footer >= 0 ? footer : last) + 1).filter((line) => line.trim());
  const text = shown.slice(-DIALOG_LINES).join("\n");
  // Without the cursor, so that moving it does not make another box.
  const plain = text.replace(/^( *)(❯|›|>) /gm, "$1  ");
  const id = createHash("sha256").update(`${pane}\n${plain}`).digest("hex").slice(0, 8);
  return { text, id, options, selected };
}

// --- the daemon: tell the leader ---

const records = () => readJson(file("prompts.json"), []);
function saveRecords(list) {
  writeFileSync(file("prompts.json.tmp"), JSON.stringify(list));
  renameSync(file("prompts.json.tmp"), file("prompts.json"));
}
const MEMBER_FORMAT = "#{pane_id}\t#{@agent_lead}\t#{@team_name}\t#{@agent_name}\t#{@pane_name}\t#{@team_id}";
const nameOf = (agentName, paneName, pane) => agentName || paneName || pane;

function noticeText({ team, member, pane, text, options, selected, id }, level) {
  const title = text.split("\n").filter((line) => !OPTION.test(line) && !MARKED.test(line) && !/^ *(enter|esc)\b/i.test(line.trim())).slice(0, 6);
  const choices = options.map(({ number, text: option }, i) => `${number}. ${option}${i === selected ? "（当前选中）" : ""}`);
  const how = {
    notify: "当前设置只有用户能处理：请告诉用户，在 AI Hub 的 agent 树里点这个成员（🔔 wait），去那个面板回答。",
    low: `当前设置允许你代确认低风险的情况（信任团队自己的工作区，或内容与已信任的完全相同的钩子）：answer_prompt，member="${member}"，prompt="${id}"，choice=选项编号。其他情况请告诉用户，在 AI Hub 的 agent 树里点这个成员（🔔 wait）去回答。`,
    all: `当前设置允许你代确认：answer_prompt，member="${member}"，prompt="${id}"，choice=选项编号；用户会收到通知。拿不准时请告诉用户，在 AI Hub 的 agent 树里点这个成员（🔔 wait）去回答。`,
  }[level];
  return [`「${team}」团队的成员「${member}」（${pane}）停在一个确认框上，什么也做不了：`, ...title.map((line) => `  ${line.trim()}`), `选项：${choices.join("；")}`, `确认框编号：${id}`, how].join("\n");
}

// Looks at the panes of one server: all members, or only those with a box (full is false).
async function scanServer(server, list, submit, now, seen, looked, full, event) {
  const tmux = tmuxAt(server);
  const panes = full
    ? (await tmux("list-panes", "-a", "-F", MEMBER_FORMAT)).split("\n").map((line) => line.split("\t")).filter(([, lead]) => lead)
    : list.filter((record) => record.tmux === server).map(({ pane, leader, team, member, teamId }) => [pane, leader, team, member, "", teamId]);
  for (const [pane, leader, team, agentName, paneName, teamId = ""] of panes) {
    const screen = await tmux("capture-pane", "-p", "-t", pane).catch(() => null);
    looked.add(`${server} ${pane}`);
    const found = screen === null ? null : findPrompt(screen, pane);
    if (!found) continue;
    seen.add(`${server} ${pane}`);
    let record = list.find((other) => other.tmux === server && other.pane === pane);
    if (record?.id !== found.id) {
      if (record) {
        list.splice(list.indexOf(record), 1); // another box: it counts from now
        boxGone(record, event, now);
      }
      record = { tmux: server, pane, id: found.id, team, teamId, member: nameOf(agentName, paneName, pane), leader, text: found.text, options: found.options, selected: found.selected, since: now, notified: false };
      list.push(record);
    }
    Object.assign(record, { selected: found.selected, options: found.options });
    if (record.notified || now - record.since < PROMPT_WAIT_MS) continue;
    record.notified = now;
    event?.({ team: teamId, kind: "prompt", pane, ref: `${pane} ${found.id}`, value: found.text.split("\n")[0].trim() }); // see retro.mjs
    const to = await tmux("display-message", "-p", "-t", leader, "#{?#{@agent_name},#{@agent_name},#{?#{@pane_name},#{@pane_name},#{pane_id}}}").catch(() => "");
    if (!to) continue; // the leader is gone; the sidebar still shows the member as waiting
    submit({ type: "notice", system: true, sender: "", target: leader, from: SYSTEM_SENDER, to, route: `${SYSTEM_SENDER} → ${to}`, body: noticeText(record, promptLevel()), tmux: server }, () => {});
  }
}

// Started once by the daemon. Every 3 seconds it looks at the members on each tmux server it
// knows; in between, every half second, only at those with a box, so that a box that closes and
// soon comes again, as after it was answered, counts as a new one.
// A box that the leader was told about, and that is gone, makes events for retro.mjs: how long it
// stayed, and whether the user answered it (no answer of the leader in prompt-answers.jsonl).
function boxGone(record, event, now) {
  if (!record.notified || !event) return;
  const ref = `${record.pane} ${record.id}`;
  event({ team: record.teamId ?? "", kind: "prompt_gone", pane: record.pane, ref, value: now - record.since });
  let answers = [];
  try {
    answers = readFileSync(file("prompt-answers.jsonl"), "utf8").trim().split("\n").slice(-50);
  } catch {}
  const byLeader = answers.some((text) => {
    try {
      const { pane, result, time } = JSON.parse(text);
      return pane === record.pane && result === "ok" && Date.parse(time) >= record.since;
    } catch {
      return false;
    }
  });
  if (!byLeader) event({ team: record.teamId ?? "", kind: "answered", pane: record.pane, ref, value: "user" });
}

export function watchPrompts({ state, event }, submit) {
  let running = false;
  let lastFull = 0;
  setInterval(async () => {
    if (running) return;
    running = true;
    try {
      const before = JSON.stringify(records());
      const list = records();
      const [seen, looked] = [new Set(), new Set()];
      const now = Date.now();
      const full = now - lastFull >= PROMPT_TICK_MS;
      if (full) lastFull = now;
      if (!full && !list.length) return;
      for (const server of [...state.servers]) {
        try {
          await scanServer(server, list, submit, now, seen, looked, full, event);
        } catch {} // the server may have just stopped
      }
      // A box that is gone is forgotten, so that it counts again when it comes back.
      const kept = list.filter((record) => state.servers.includes(record.tmux) && (seen.has(`${record.tmux} ${record.pane}`) || !looked.has(`${record.tmux} ${record.pane}`)));
      for (const record of list) if (!kept.includes(record)) boxGone(record, event, now);
      if (JSON.stringify(kept) !== before) saveRecords(kept);
    } catch {
    } finally {
      running = false;
    }
  }, PROMPT_CHECK_MS);
}

// --- the leader answers ---

const inside = (dir, root) => Boolean(root) && (dir === root || dir.startsWith(`${root.replace(/\/$/, "")}/`));
const real = (path) => {
  try {
    return realpathSync(path);
  } catch {
    return path;
  }
};

// The CODEX_HOME that the agent in a pane was started with: an expert that runs as Codex has one
// of its own, see expertOptions in experts.mjs.
async function codexHomeOf(tmux, pane) {
  const [expert, type] = (await tmux("display-message", "-p", "-t", pane, "#{@agent_expert}\t#{@agent_type}").catch(() => "")).split("\t");
  return (expert && type === "codex" && expertCodexHome(expert)) || process.env.CODEX_HOME || join(homedir(), ".codex");
}

// The hooks that Codex would ask about for a pane: those of its CODEX_HOME, and of .codex folders
// from its directory up. Returns null for hooks that cannot be checked here.
function hooksFor(home, dir) {
  const files = [join(home, "hooks.json")];
  for (let at = dir; at && at !== dirname(at); at = dirname(at)) files.push(join(at, ".codex/hooks.json"));
  const hashes = [];
  for (const path of files) {
    let hooks;
    try {
      hooks = JSON.parse(readFileSync(path, "utf8")).hooks ?? {};
    } catch (error) {
      if (error.code === "ENOENT") continue;
      return null; // unreadable: cannot be checked
    }
    for (const [event, groups] of Object.entries(hooks)) {
      for (const group of Array.isArray(groups) ? groups : []) {
        for (const handler of group?.hooks ?? []) {
          const hash = hookHash(event, group.matcher, handler);
          if (!hash) return null;
          hashes.push(hash);
        }
      }
    }
  }
  return hashes;
}

// trust-dir, hooks-same or other: see the head of this file.
export async function classify(tmux, pane, found, choice) {
  const option = found.options[choice]?.text ?? "";
  const { text } = found;
  if ((/Folder access/.test(text) && /Trust this folder\?/.test(text)) || (/Accessing workspace/.test(text) && /trust this folder/i.test(text))) {
    if (!/^(Trust and continue|Yes, I trust this folder)\b/i.test(option)) return "other";
    // Every absolute path in the box: "/" at the start of a line, or after a space, a quote, a
    // bracket, a colon or "=", up to a space, a quote or a closing bracket. One cut by a line break
    // is not in the work tree, so the answer is "other" then: when in doubt, "other".
    // Claude often shows them from "~": that is the home folder, checked the same way.
    const paths = [...text.matchAll(/(?:^|[\s"'“‘(（\[:：=])((?:\/|~(?=$|[\s"'”’)）\]/.,;:。，；：]))[^\s"'”’)）\]]*)/gm)].map((match) => {
      const path = match[1].replace(/[.,;:。，；：]+$/, "");
      return { at: match.index, path: path === "~" ? homedir() : path.startsWith("~/") ? join(homedir(), path.slice(2)) : path };
    });
    // Trust that applies to the repository root is fine when the root is in the work tree too, as a
    // project of a repo workspace is: the first path after those words, checked on its own too.
    const mention = /repository root|will apply to/i.exec(text);
    const root = mention && paths.find(({ at }) => at >= mention.index)?.path;
    if (mention && !root) return "other";
    const [dir, tree] = (await tmux("display-message", "-p", "-t", pane, "#{pane_current_path}\t#{@team_worktree}")).split("\t");
    const fields = (tree ?? "").split("‖"); // "<repository>‖<work tree>‖<branch>", see team.mjs
    const workTree = fields.length > 1 ? fields[1] : fields[0];
    if (!workTree || !inside(real(dir), real(workTree))) return "other";
    if (root && !inside(real(root), real(workTree))) return "other";
    return paths.every(({ path }) => inside(real(path), real(workTree))) ? "trust-dir" : "other";
  }
  if (/Hooks need review/.test(text) && /^Trust all and continue\b/.test(option)) {
    const home = await codexHomeOf(tmux, pane);
    const dir = await tmux("display-message", "-p", "-t", pane, "#{pane_current_path}");
    const wanted = hooksFor(home, dir);
    let config = "";
    try {
      config = readFileSync(join(home, "config.toml"), "utf8");
    } catch {}
    if (!wanted?.length || /^\[hooks\.(?!state[.\]])/m.test(config)) return "other"; // hooks in config.toml itself are not checked
    const trusted = new Set([...config.matchAll(/^trusted_hash\s*=\s*"([^"]+)"/gm)].map(([, hash]) => hash));
    return wanted.every((hash) => trusted.has(hash)) ? "hooks-same" : "other";
  }
  return "other";
}

const ALLOWED = { notify: [], low: ["trust-dir", "hooks-same"], all: ["trust-dir", "hooks-same", "other"] };
const SUMMARY = { "trust-dir": "信任团队自己的工作区", "hooks-same": "信任内容与已信任的相同的钩子", other: "其他确认框" };

function fail(text) {
  console.error(`agent-msg: ${text}`);
  process.exit(1);
}

async function answer(self, member, id, choiceText) {
  const server = process.env.AGENT_MSG_TMUX;
  const tmux = tmuxAt(server);
  if (!member || !id || !/^\d+$/.test(choiceText ?? "")) fail("usage: answer_prompt with member, prompt (the number of the box in the notice) and choice (the number of an option)");
  const panes = (await tmux("list-panes", "-a", "-F", MEMBER_FORMAT)).split("\n").map((line) => line.split("\t"));
  const matches = panes.filter(([pane, , , agentName, paneName]) => pane === member || agentName === member || paneName === member);
  const mine = matches.filter(([, lead]) => lead === self);
  if (!mine.length) fail(matches.length ? `${member} is not in a team of yours; only its leader may answer for it` : `no member called ${member}`);
  if (mine.length > 1) fail(`${member} names several members; give its pane ID instead`);
  const [pane, , team, agentName, paneName] = mine[0];
  const name = nameOf(agentName, paneName, pane);
  const level = promptLevel();
  if (level === "notify") fail("NOT ANSWERED: the user set that only the user answers confirmation boxes of members. Tell the user, who can answer it in that pane, see 待处理 in the sidebar");
  const capture = () => tmux("capture-pane", "-p", "-t", pane).then((screen) => findPrompt(screen, pane), () => null);
  const found = await capture();
  if (!found || found.id !== id) fail(`NOT ANSWERED: the box ${id} of ${name} changed or is gone; wait for the next notice`);
  const target = found.options.findIndex(({ number }) => number === Number(choiceText));
  if (target < 0) fail(`NOT ANSWERED: the box has no option ${choiceText}`);
  const kind = await classify(tmux, pane, found, target);
  if (!ALLOWED[level].includes(kind)) fail(`NOT ANSWERED: the user lets you answer only low risks (trusting the team's own work tree, or hooks whose content is trusted already), and this is not one. Tell the user, who can answer it in that pane, see 待处理 in the sidebar`);

  // Arrow keys, not numbers: a number confirms at once in some boxes, and Claude's trust box has none.
  let result = "failed";
  let detail = "";
  const steps = target - found.selected;
  if (found.selected < 0) detail = "no option is selected";
  else {
    for (let i = 0; i < Math.abs(steps); i++) await tmux("send-keys", "-t", pane, steps > 0 ? "Down" : "Up");
    await sleep(300);
    const moved = await capture();
    if (!moved || moved.id !== id || moved.selected !== target) detail = "the cursor did not reach that option, so Enter was not pressed";
    else {
      await tmux("send-keys", "-t", pane, "Enter");
      for (let i = 0; i < 15 && result !== "ok"; i++) {
        await sleep(200);
        const after = await capture();
        if (!after || after.id !== id) result = "ok";
      }
      if (result !== "ok") detail = "the box is still there after 3 seconds";
    }
  }
  const option = found.options[target].text;
  const by = await tmux("display-message", "-p", "-t", self, "#{?#{@agent_name},#{@agent_name},#{?#{@pane_name},#{@pane_name},#{pane_id}}}").catch(() => self);
  const summary = found.text.split("\n").find((line) => line.trim() && !OPTION.test(line) && !MARKED.test(line))?.trim() ?? "";
  appendFileSync(file("prompt-answers.jsonl"), `${JSON.stringify({ time: new Date().toISOString(), team, member: name, pane, summary, kind, choice: Number(choiceText), option, by, level, result, detail })}\n`);
  const told = result === "ok" ? `${by} answered for ${team}:${name}: "${summary}" → ${option}` : `${by} could not answer for ${team}:${name} (${detail}); please answer "${summary}" in ${pane}`;
  await new Promise((resolve) => execFile(script, ["notice", told], { env: { ...process.env, TMUX: server } }, resolve));
  if (result !== "ok") fail(`NOT ANSWERED: ${detail}. The user was told; tell the user, too`);
  console.log(`Answered the box ${id} of ${name} with ${choiceText}. ${option} (${SUMMARY[kind]}). The user was told.`);
}

if (process.argv[1] && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)) && process.argv[2] === "answer") {
  await answer(...process.argv.slice(3));
}
