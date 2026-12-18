// Codex waiting for the review of an approval request: in auto mode it has a model review a
// command before it runs it, and that can take half an hour, while its leader thinks it works.
// Meanwhile it takes no messages, and only Esc in its pane ends it early; agent-msg never presses
// it. The daemon asks "agent-msg.sh reviewing" which panes wait so (watchReviewing), and once one
// has waited longer than the user chose ("reviewNotify" in team.json, minutes), tells its leader
// and those who wait for it. The sidebar marks those panes (reviewingNow). See "任务 #1093" in
// docs/delivery-design.md.

import { execFile } from "node:child_process";
import { renameSync, writeFileSync } from "node:fs";
import { file, readJson, readSettings, script } from "./common.mjs";
import { isOpen } from "./store.mjs";

const REVIEW_TICK_MS = Number(process.env.AGENT_MSG_REVIEW_TICK || 10) * 1000;
const MISSES = 2; // scans without the status line before a pane is forgotten: it may flicker
const DEFAULT_MINUTES = 5;

// How long a pane waits before it is told about, or 0 when nobody is told.
export const reviewNotifyMs = () => {
  if (process.env.AGENT_MSG_REVIEW_NOTIFY) return Number(process.env.AGENT_MSG_REVIEW_NOTIFY) * 1000;
  const minutes = readSettings().reviewNotify;
  return (typeof minutes === "number" && minutes >= 0 ? minutes : DEFAULT_MINUTES) * 60000;
};

// The records: [{ tmux, pane, since, secs, command, notified, misses }]. "since" comes from the
// time that the screen shows, so a restarted daemon does not count again. A narrow pane shows no
// time ("-" from agent-msg.sh, secs null): then since stays, or is when the pane was first seen.
const records = () => readJson(file("reviewing.json"), []);
function saveRecords(list) {
  writeFileSync(file("reviewing.json.tmp"), JSON.stringify(list));
  renameSync(file("reviewing.json.tmp"), file("reviewing.json"));
}

// For the sidebar: pane -> { since, notified } of the panes of one tmux server that wait for a review.
export const reviewingNow = (server) => new Map(records().filter((record) => record.tmux === server).map(({ pane, since, notified }) => [pane, { since, notified }]));

// Runs agent-msg.sh, or tmux, on the server that a $TMUX value names.
const runAt = (server, command, args) =>
  new Promise((resolve, reject) => {
    const env = { ...process.env, TMUX: server };
    delete env.TMUX_PANE;
    execFile(command, args, { env, timeout: 30000 }, (error, stdout) => (error ? reject(error) : resolve(stdout.replace(/\n$/, ""))));
  });
const NAME_FORMAT = "#{?#{@agent_name},#{@agent_name},#{?#{@pane_name},#{@pane_name},#{pane_id}}}";
const nameOf = (server, pane) => runAt(server, "tmux", ["display-message", "-p", "-t", pane, NAME_FORMAT]).catch(() => "");
const waited = (secs) => (secs >= 60 ? `${Math.floor(secs / 60)} 分钟` : `${secs} 秒`); // seconds only in tests

function noticeText({ team, member, pane, since, command }) {
  const secs = Math.round((Date.now() - since) / 1000);
  return [
    `${team ? `「${team}」的成员` : "成员"}「${member}」（${pane}）卡在 Codex 的权限审核（Reviewing approval request）已 ${waited(secs)}，这期间收不到消息，发给它的消息会继续排队。`,
    `被审核的命令：${command || "屏幕上没有显示"}`,
    "建议：请用户在那个面板按 Esc 中断，再让它重跑，或者把命令拆小；也可以由组长自己跑这条命令，并在汇报里说明。agent-msg 不会替它按 Esc。",
  ].join("\n");
}

// Tells the leader of a pane, and the senders of its open questions and of the messages that wait
// for it, once; only panes of this server, and not the pane itself.
async function tell(server, record, state, submit, event) {
  const [lead = "", teamId = "", team = ""] = (await runAt(server, "tmux", ["display-message", "-p", "-t", record.pane, "#{@agent_lead}\t#{@team_id}\t#{@team_name}"]).catch(() => "")).split("\t");
  const member = await nameOf(server, record.pane);
  const panes = [
    lead,
    ...state.questions.filter((question) => question.tmux === server && question.target === record.pane && isOpen(question)).map(({ sender }) => sender),
    ...state.jobs.filter((job) => job.tmux === server && job.target === record.pane && !job.host).map(({ sender }) => sender),
  ];
  const body = noticeText({ ...record, team, member: member || record.pane });
  event?.({ team: teamId, kind: "reviewing", pane: record.pane, ref: `${record.pane} ${record.since}`, value: record.command });
  for (const target of new Set(panes.filter((pane) => pane && pane !== record.pane))) {
    const to = await nameOf(server, target);
    if (!to) continue; // gone, or on another machine
    submit({ type: "notice", system: "这是 agent-msg 程序自动发出的通知。", sender: "", target, from: "AI中心", to, route: `AI中心 → ${to}`, body, tmux: server }, () => {});
  }
}

async function scan(server, list, state, submit, event, now) {
  const text = await runAt(server, script, ["reviewing"]);
  const found = new Map(
    text
      .split("\n")
      .filter(Boolean)
      .map((line) => line.split("\t"))
      .map(([pane, secs, command = ""]) => [pane, { secs: /^[0-9]+$/.test(secs) ? Number(secs) : null, command }]),
  );
  for (const [pane, { secs, command }] of found) {
    let record = list.find((other) => other.tmux === server && other.pane === pane);
    if (record && secs !== null && record.secs !== null && secs < record.secs) {
      list.splice(list.indexOf(record), 1); // another review
      record = undefined;
    }
    if (!record) {
      record = { tmux: server, pane, since: now - (secs ?? 0) * 1000, secs, command, notified: 0, misses: 0 };
      list.push(record);
    }
    if (secs !== null && record.secs === null) record.since = now - secs * 1000; // the time shows again
    if (secs !== null) record.secs = secs;
    Object.assign(record, { misses: 0, command: command || record.command });
    const limit = reviewNotifyMs();
    if (limit > 0 && !record.notified && now - record.since >= limit) {
      record.notified = now;
      await tell(server, record, state, submit, event);
    }
  }
  for (const record of list) if (record.tmux === server && !found.has(record.pane)) record.misses++;
}

// Started once by the daemon.
export function watchReviewing({ state, event }, submit) {
  let running = false;
  setInterval(async () => {
    if (running) return;
    running = true;
    try {
      const before = JSON.stringify(records());
      let list = records().filter((record) => state.servers.includes(record.tmux));
      const now = Date.now();
      for (const server of [...state.servers]) {
        try {
          await scan(server, list, state, submit, event, now);
        } catch {} // the server may have just stopped
      }
      list = list.filter((record) => record.misses < MISSES);
      if (JSON.stringify(list) !== before) saveRecords(list);
    } catch {
    } finally {
      running = false;
    }
  }, REVIEW_TICK_MS);
}
