#!/usr/bin/env node
// Background process behind agent-msg: one per user, started by the first message and
// gone when tmux is. It queues messages, delivers each one once the target agent has an
// empty input box, and keeps a history. agent-msg.sh does all the tmux work.
// It listens on a Unix socket in a private directory, never on the network. Agents on another
// machine are reached over SSH: this daemon runs "agent-msg bridge" there, hands over the
// questions, and collects the answers. The other machine cannot start a conversation here.
// common.mjs has the shared helpers, store.mjs the saved state, ssh.mjs the connections, and
// remote.mjs the work with other machines.
import { execFile } from "node:child_process";
import { createServer } from "node:net";
import { chmodSync, readFileSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { BLOCK_NOTIFY_MS, BROWSE_PRESS_MS, cleanBody, compose, EXPIRE_MS, file, SYSTEM_SENDER, NOT_READY, readJson, readSettings, request, requestOrStart, sleep, socketPath, start, USER_IDLE_MS, watchProgram } from "./common.mjs";
import { canConnect, problems, runBridge } from "./ssh.mjs";
import { createRemote } from "./remote.mjs";
import { createStore, isOpen } from "./store.mjs";
import { followServers } from "./size.mjs";
import { dropGone } from "./waiting.mjs";
import { watchPrompts } from "./prompts.mjs";
import { watchReviewing } from "./reviewing.mjs";
import { createRounds } from "./retro.mjs";
import { checkRound } from "./rules.mjs";
import { checkSkillsRound } from "./skills.mjs";
import { membersOf } from "./ops.mjs";

const PROTOCOL = 2; // raise it when the lines sent between two machines change; agent-msg.sh compares it
const REPLY_MS = 5000; // how long a sender waits before it is told "queued"
const REMIND_MS = Number(process.env.AGENT_MSG_REMIND || 600) * 1000; // tell the user about an unanswered question
const KEEP_QUESTIONS_MS = 24 * 3600 * 1000;
const TICK_MS = 1000;
const SSH_REPLY_MS = 20000; // like REPLY_MS, for another machine
const SELF_CHECK_MS = 10 * 60 * 1000;
const VISIT_MS = 10000; // how long a lookup waits for the machines behind ssh panes; only connecting takes long

// Exit statuses of "agent-msg.sh deliver" and "submit-left" for a message that was not submitted:
// it is in the input box, or it could not be seen there after pasting.
const STUCK = 76;
const STUCK_UNSEEN = 77;
const STUCK_RETRY_MS = Number(process.env.AGENT_MSG_STUCK_RETRY || 15) * 1000; // how often Enter is tried again
const STUCK_NOTIFY_MS = Number(process.env.AGENT_MSG_STUCK_NOTIFY || 30) * 1000; // when the sender and the leader are told

// Why a message cannot be typed into a pane: "agent-msg.sh ready" says it in the line
// "not-ready <reason>", and for a read-only view also the agent and the key that leaves it.
const BLOCKING = ["browsing", "asks"]; // only the user can end these: the sender and the lead are told
const VIEWS = { codex: "Codex 的记录浏览界面", claude: "Claude 的详细记录视图" };
const KEY_NAMES = { Escape: "Esc", "C-o": "Ctrl+O" };
const notReady = (text) => {
  const [, reason = "busy", agent = "", key = ""] = String(text).match(/^not-ready (\w+)(?: (\S*))?(?: (\S+))?$/m) ?? [];
  return { reason, agent, key };
};
const duration = (ms) => (ms >= 60000 ? `${Math.round(ms / 60000)} 分钟` : `${Math.round(ms / 1000)} 秒`); // short ones only in tests
const viewOf = ({ agent }) => VIEWS[agent] ?? "只读的记录界面";
const keyName = ({ key }) => KEY_NAMES[key] ?? key;
// What the pane does, after "它", for the notices; and in English for the history.
const whyText = (blocked) =>
  ({ browsing: `停在 ${viewOf(blocked)}`, reviewing: "卡在 Codex 的权限审核里", asks: "停在确认框或菜单上", typed: "的输入框里有没发出的文字", ssh: "所在的 ssh 面板不在 agent 的输入框里" })[blocked.reason] ?? "一直没有空的输入框（可能一直在忙）";
const whyDetail = (blocked, minutes) =>
  ({ browsing: `the agent stayed in a read-only view for ${minutes} min`, reviewing: `the agent was reviewing an approval request for ${minutes} min`, asks: `the agent asked the user something for ${minutes} min`, typed: `the input box of the agent had text in it for ${minutes} min`, ssh: `the ssh pane was not at the input box of an agent for ${minutes} min` })[blocked.reason] ?? "the agent never had an empty input box";
// Whether the daemon may leave a read-only view for the user, see the settings of the sidebar.
const leaveBrowse = () => readSettings().leaveBrowse !== false;

// Runs tmux on the server of a job, for what agent-msg.sh has no command for.
const tmuxOf = (job, ...args) =>
  new Promise((resolve) => {
    const env = { ...process.env, TMUX: job.tmux };
    delete env.TMUX_PANE;
    execFile("tmux", args, { env, timeout: 10000 }, (error, stdout) => resolve(error ? "" : stdout.replace(/\n$/, "")));
  });
// The id of the team of the first of these panes that is in one, for events.jsonl.
const teamOf = async (job, ...panes) => {
  for (const pane of panes.filter((pane) => /^%\d+$/.test(pane ?? ""))) {
    const team = await tmuxOf(job, "display-message", "-p", "-t", pane, "#{@team_id}");
    if (team) return team;
  }
  return "";
};

// Types messages into the panes, in order for each target, and reminds the user of questions
// without an answer. A message that stays in the input box keeps its place at the head of the
// queue: Enter is tried again now and then, and the sender and the leader are told once.
function createDelivery({ state, waiting, save, record, event, runScript, finish }, remote, notify) {
  const busy = new Set(); // targets being delivered to right now
  const becomeStuck = (job, code, text) => {
    const now = Date.now();
    if (!job.stuck)
      teamOf(job, job.target, job.sender).then((team) => {
        if (job.stuck) job.stuck.team = team;
        event({ team, kind: "stuck", pane: job.target, ref: `#${job.id}`, value: text || "Enter did nothing" });
      });
    job.stuck = { since: job.stuck?.since ?? now, last: now, detail: text || "Enter did nothing", tries: (job.stuck?.tries ?? 0) + 1, notified: job.stuck?.notified, seen: code === STUCK || Boolean(job.stuck?.seen), team: job.stuck?.team };
    save();
    // The sender learns at once why it is not delivered yet.
    const answer = waiting.get(job.id);
    if (!answer) return;
    waiting.delete(job.id);
    record(job, "queued", job.stuck.detail);
    answer({ status: "queued", detail: `stuck: ${job.stuck.detail}` });
  };
  const after = (job) => state.jobs.filter((other) => other.key === job.key && other !== job).length;
  // Tell the sender and the leader of the target's team, once, through the queue like all others.
  const tellStuck = async (job) => {
    job.stuck.notified = Date.now();
    save();
    const text = `${job.to}（${job.target}）的输入框里有消息 #${job.id} 没有提交（${job.stuck.detail}），它之后的 ${after(job)} 条消息在排队。`;
    runScript(job, ["notice", `message ${job.id} → ${job.to} is stuck in the input box; press Enter in ${job.target}`]);
    await tell(job, `${text}\n处理：在那个面板按回车；面板太小时先 tmux resize-pane -Z -t ${job.target} 放大再按回车。agent-msg 会继续每 ${STUCK_RETRY_MS / 1000} 秒重试。`);
  };
  const tell = async (job, body) => {
    if (job.system) return; // a notice about a notice would only add to the queue
    const lead = await tmuxOf(job, "display-message", "-p", "-t", job.target, "#{@agent_lead}");
    const told = new Set([job.target]);
    for (const pane of [job.sender, lead]) {
      if (!/^%\d+$/.test(pane ?? "") || told.has(pane)) continue;
      told.add(pane);
      const name = await tmuxOf(job, "display-message", "-p", "-t", pane, "#{?#{@pane_name},#{@pane_name},#{@agent_name}}");
      if (!(await tmuxOf(job, "display-message", "-p", "-t", pane, "#{pane_id}"))) continue; // closed meanwhile
      notify({ action: "submit", type: "notice", system: "这是 agent-msg 程序自动发出的通知。", sender: "", target: pane, from: "agent-msg", to: name || pane, route: `agent-msg → ${name || pane}`, body, tmux: job.tmux });
    }
  };

  // The panes that cannot take messages, for the sidebar: queue.json "undeliverable", by the key of
  // their jobs. Kept until a message is delivered there, or the pane has no queue and shows neither
  // a read-only view nor a question.
  state.undeliverable ??= {};
  const markUndeliverable = (job) => {
    const { reason, since } = job.blocked;
    const ids = state.jobs.filter((other) => other.key === job.key).map(({ id }) => id);
    state.undeliverable[job.key] = { tmux: job.tmux, pane: job.target, reason, since, ids: ids.length ? ids : [job.id] };
    save();
  };
  let cleared = 0;
  const clearUndeliverable = async () => {
    if (Date.now() - cleared < 10000) return;
    cleared = Date.now();
    for (const [key, { tmux, pane }] of Object.entries(state.undeliverable)) {
      if (state.jobs.some((job) => job.key === key)) continue;
      const { code, text } = await runScript({ tmux }, ["ready", pane]);
      if (code !== NOT_READY || !BLOCKING.includes(notReady(text).reason)) delete state.undeliverable[key];
    }
    save();
  };
  // Nobody uses a tmux client that shows the window of the pane, or none shows it.
  const nobodyAt = async (job) => {
    const window = await tmuxOf(job, "display-message", "-p", "-t", job.target, "#{window_id}");
    if (!window) return false;
    const clients = (await tmuxOf(job, "list-clients", "-F", "#{client_activity} #{window_id}")).split("\n").filter(Boolean);
    return clients.every((line) => {
      const [activity, shown] = line.split(" ");
      return shown !== window || Date.now() - Number(activity) * 1000 >= USER_IDLE_MS;
    });
  };
  // A message that cannot be typed now: why, since when, and what was done about it.
  const block = async (job, text) => {
    const now = Date.now();
    const { reason, agent, key } = notReady(text);
    if (job.blocked?.reason !== reason) job.blocked = { reason, since: now, reads: 0, notified: 0, pressed: job.blocked?.pressed ?? 0 };
    Object.assign(job.blocked, { agent, key, reads: job.blocked.reads + 1 });
    const { blocked } = job;
    save();
    if (!BLOCKING.includes(reason) || now - blocked.since < BLOCK_NOTIFY_MS) return;
    markUndeliverable(job);
    const press = reason === "browsing" && key && leaveBrowse();
    if (!blocked.notified) {
      blocked.notified = now;
      save();
      const head = `${job.to}（${job.target}）${whyText(blocked)}，收不到消息；消息 #${job.id} 和之后 ${after(job)} 条在排队。`;
      const how =
        reason === "asks"
          ? "处理：需要用户在那个面板里选。"
          : `处理：在那个面板${key ? `按 ${keyName(blocked)} ` : "退出这个界面"}回到输入框。${press && !blocked.pressed ? `若 ${duration(BROWSE_PRESS_MS)}内没人操作那个面板，agent-msg 会替你按一次。` : ""}`;
      runScript(job, ["notice", `${job.to} (${job.target}) cannot take messages: ${reason}`]);
      await tell(job, `${head}\n${how}`);
    }
    // Leave a read-only view for the user, once: its footer names the key, it was seen at least
    // twice, for long enough, and nobody uses that pane.
    if (!press || blocked.pressed || blocked.reads < 2 || now - blocked.since < BROWSE_PRESS_MS || !(await nobodyAt(job))) return;
    blocked.pressed = Date.now();
    save();
    const { code } = await runScript(job, ["leave-browse", job.target]);
    teamOf(job, job.target, job.sender).then((team) => event({ team, kind: "left-browse", pane: job.target, ref: `#${job.id}`, value: key }));
    await tell(job, code === 0 ? `agent-msg 已在 ${job.to}（${job.target}）自动按了一次 ${keyName(blocked)}，它回到了输入框，排队的消息会照常送达。` : `agent-msg 已在 ${job.to}（${job.target}）自动按了一次 ${keyName(blocked)}，但它仍停在 ${viewOf(blocked)}，不会再按；请在那个面板手动回到输入框。`);
  };
  // Tell the sender and the lead that a message was not delivered, and why.
  const expire = async (job) => {
    const blocked = job.blocked && job.blocked.reason !== "busy" ? job.blocked : { reason: "busy", since: job.created };
    const minutes = Math.round((Date.now() - blocked.since) / 60000);
    finish(job, "expired", whyDetail(blocked, minutes));
    // The next message to that pane waits for the same thing: it is not told again, nor pressed twice.
    const next = state.jobs.find((other) => other.key === job.key);
    if (next && job.blocked && !next.blocked) next.blocked = { ...job.blocked };
    if (BLOCKING.includes(blocked.reason)) markUndeliverable(next ?? job);
    await tell(job, `消息 #${job.id} 发给 ${job.to}（${job.target}）已过期没有送到：它${whyText(blocked)}已有 ${duration(Date.now() - blocked.since)}。请处理那个面板后重发。`);
  };
  // A message that was not submitted: press Enter again now and then, while it is still ours.
  const retry = async (job) => {
    const now = Date.now();
    if (now - job.stuck.since > EXPIRE_MS) return finish(job, "failed", `stayed in the input box of ${job.to} (${job.target}): ${job.stuck.detail}`);
    if (!job.stuck.notified && now - job.stuck.since >= STUCK_NOTIFY_MS) await tellStuck(job);
    if (now - job.stuck.last < STUCK_RETRY_MS) return;
    const { code, text } = await runScript(job, ["submit-left", job.target], job.text);
    if (code === STUCK || code === STUCK_UNSEEN) return becomeStuck(job, STUCK, text);
    if (code !== 0) return finish(job, "failed", text);
    if (job.stuck.seen) return finish(job, "delivered", `submitted after ${job.stuck.tries + 1} tries`);
    // It was never seen in the box, and is not there now. With an empty box it was not typed in:
    // type it once more, and give up the second time.
    if ((await runScript(job, ["ready", job.target])).code !== 0) {
      job.stuck.last = Date.now();
      return save();
    }
    if (job.retyped) return finish(job, "failed", `the text never appeared in the input box of ${job.to} (${job.target})`);
    job.retyped = true;
    event({ team: job.stuck.team, kind: "unstuck", pane: job.target, ref: `#${job.id}`, value: Date.now() - job.stuck.since });
    delete job.stuck;
    save();
  };
  const deliver = async (job) => {
    busy.add(job.key);
    try {
      if (job.host) return await remote.deliver(job);
      if (job.stuck) return await retry(job);
      let { code, text } = await runScript(job, ["ready", job.target]);
      if (code === 0 && job.via)
        ({ code, text } = await remote.prepareVisitor(job).catch((error) => ({ code: error.fatal ? 1 : NOT_READY, text: error.message })));
      if (code === 0) {
        // Remember the attempt first: after a crash, never type the same message twice.
        job.delivering = true;
        save();
        ({ code, text } = await runScript(job, ["deliver", job.sender, job.target], job.text));
        job.delivering = false;
      }
      if (code === 0) {
        finish(job, "delivered", "");
        if (state.undeliverable[job.key]) {
          delete state.undeliverable[job.key];
          save();
        }
      } else if (code === STUCK || code === STUCK_UNSEEN) {
        delete job.blocked;
        becomeStuck(job, code, text);
      } else if (code !== NOT_READY) finish(job, "failed", text);
      else if (Date.now() - job.created > EXPIRE_MS) await expire(job);
      else await block(job, text);
    } finally {
      busy.delete(job.key);
    }
  };
  const tick = () => {
    clearUndeliverable();
    const seen = new Set(busy);
    for (const job of [...state.jobs]) {
      if (seen.has(job.key)) continue; // keep the order for each target
      seen.add(job.key);
      deliver(job);
    }
    remote.tick();
  };
  // Agents are not nagged: only the user is told, once, that an answer is missing.
  const remind = () => {
    const now = Date.now();
    const open = state.questions.filter((question) => isOpen(question) && !question.reminded && question.tmux !== "ssh");
    for (const question of open) {
      if (now - question.delivered < REMIND_MS || state.jobs.some((job) => job.replyTo === question.id)) continue;
      question.reminded = now;
      save();
      teamOf(question, question.target, question.sender).then((team) => event({ team, kind: "reminded", pane: question.target, ref: `#${question.id}` }));
      runScript(question, ["notice", `${question.to} has not answered question ${question.id} from ${question.from}`]);
    }
    state.questions = state.questions.filter((question) => now - question.created < KEEP_QUESTIONS_MS);
    state.outbox = state.outbox.filter((item) => now - item.time < KEEP_QUESTIONS_MS);
    // A leader waits for the decision on its proposal: it learns that nobody will decide. A notice
    // for a leader that is gone is dropped like any other, see dropGone.
    const expired = state.proposals.filter((proposal) => now - proposal.time >= KEEP_QUESTIONS_MS);
    state.proposals = state.proposals.filter((proposal) => !expired.includes(proposal));
    for (const { tmux, lead, from, team, id } of expired)
      notify({ action: "submit", type: "notice", system: true, sender: "", target: lead, from: SYSTEM_SENDER, to: from, route: `${SYSTEM_SENDER} → ${from}`, body: `「${team}」的组队申请（#${id}）放了 24 小时没有处理，已作废；需要就重新申请或问用户。`, tmux });
  };
  return { tick, remind, busy };
}

// Take a message from a sender: an answer for another machine is kept until it is collected, and
// everything else goes into the queue.
function createSubmit({ state, waiting, save, record, useServer }, tick) {
  return (request, answer) => {
    const { sender, target, from, to, route, raw, tmux, host, address, remote, via, system } = request;
    let { type, replyTo } = request;
    if (type === "auto") {
      const asked = (question) => isOpen(question) && question.tmux === tmux && question.sender === target && question.target === sender;
      replyTo = state.questions.findLast(asked)?.id;
      type = replyTo ? "reply" : "question";
    }
    const body = cleanBody(request.body);
    if (remote) {
      // The connection may have dropped before the first answer arrived.
      const known = state.questions.find((question) => question.remote?.peer === remote.peer && question.remote.id === remote.id);
      if (known) return answer({ id: known.id, type, status: known.delivered ? "delivered" : "queued" });
    }
    const asked = type === "reply" && state.questions.find((question) => question.id === replyTo && question.remote);
    if (asked) {
      if (asked.answered) return answer({ status: "failed", detail: `question #${replyTo} has already been answered` });
      const { peer, id } = asked.remote;
      state.outbox.push({ key: randomUUID(), time: Date.now(), peer, id, body });
      asked.answered = Date.now();
      const reply = { id: state.next++, type, replyTo, from: from || asked.to, to: asked.from, body };
      save();
      record(reply, "delivered", "");
      return answer({ id: reply.id, type, status: "saved", to: asked.from });
    }
    const job = { id: state.next++, created: Date.now(), key: host ? `ssh ${host}` : `${tmux} ${target}`, type, replyTo, sender, target, from, to, body, tmux, host, address, remote, via, route: via && route };
    if (raw) job.type = "user";
    if (system) job.system = true;
    job.text = raw ? body : compose({ ...job, route, machine: remote?.machine, system });
    if (job.type === "question") state.questions.push({ id: job.id, created: job.created, sender, target, from, to, tmux, host: host ?? via, remote });
    state.jobs.push(job);
    useServer(tmux);
    save();
    waiting.set(job.id, (result) => answer({ id: job.id, type: job.type, ...result }));
    setTimeout(() => {
      if (!waiting.delete(job.id)) return;
      record(job, "queued", "");
      answer({ id: job.id, type: job.type, status: "queued", detail: host && (problems.get(host)?.text ?? "no answer yet") });
    }, host ? SSH_REPLY_MS : REPLY_MS);
    tick();
  };
}

// tmux on the server that a $TMUX value names: { code, text }.
const tmuxOn = (server, ...args) =>
  new Promise((resolve) => {
    const env = { ...process.env, TMUX: server };
    delete env.TMUX_PANE;
    execFile("tmux", args, { env, timeout: 10000 }, (error, stdout) => resolve({ code: error ? 1 : 0, text: String(stdout).trim() }));
  });

async function listen(handle) {
  const server = createServer((connection) => {
    let data = "";
    connection.setEncoding("utf8");
    connection.on("error", () => {});
    connection.on("data", (chunk) => {
      data += chunk;
      if (!data.includes("\n")) return;
      const line = data;
      data = "";
      try {
        handle(JSON.parse(line), (result) => connection.writable && connection.end(`${JSON.stringify(result)}\n`));
      } catch (error) {
        connection.end(`${JSON.stringify({ status: "failed", detail: error.message })}\n`);
      }
    });
  });
  const open = () => new Promise((resolve, reject) => server.once("error", reject).listen(socketPath, resolve));
  try {
    await open();
  } catch (error) {
    if (error.code !== "EADDRINUSE") throw error;
    if (await request({ action: "status" }).catch(() => null)) process.exit(0); // another one is running
    unlinkSync(socketPath); // left over from a crash
    await open();
  }
  chmodSync(socketPath, 0o600);
  return statSync(socketPath).ino;
}

async function runDaemon() {
  process.umask(0o077);
  const started = Date.now();
  const updated = watchProgram();
  const store = createStore();
  const { state, waiting, save, runScript, finish, useServer } = store;
  const remote = createRemote(store);
  let submit;
  const { tick, remind, busy } = createDelivery(store, remote, (request) => submit(request, () => {}));
  submit = createSubmit(store, tick);
  store.rounds = createRounds(store, (request) => submit(request, () => {})); // retrospectives, see retro.mjs
  // Whether the rules and skills that the members had help; self-checks run in a member's directory.
  store.afterRound = async (round) => {
    checkRound(round);
    await checkSkillsRound(round, membersOf(round.team).find(({ dir }) => dir)?.dir);
  };
  watchPrompts(store, submit); // confirmation boxes that members wait at
  watchReviewing(store, submit); // Codex waiting for the review of a command, see reviewing.mjs
  let socketInode;

  const stop = () => {
    try {
      if (statSync(socketPath).ino === socketInode) {
        unlinkSync(socketPath);
        unlinkSync(file("daemon.pid")); // it stays only after a crash, see "watch" in agent-msg.sh
      }
    } catch {}
    process.exit(0);
  };

  const handle = (request, answer) => {
    if (request.action === "status") return answer({ pid: process.pid, started, jobs: state.jobs, questions: state.questions, proposals: state.proposals, problems: Object.fromEntries([...problems].map(([host, { text }]) => [host, text])) });
    if (request.action === "stop") {
      answer({ status: "stopped", queued: state.jobs.length });
      return setTimeout(stop, 50);
    }
    if (request.action === "hosts") {
      useServer(request.tmux);
      return answer(Object.fromEntries(request.hosts.map((host) => [host, remote.agentsOn(host)])));
    }
    if (request.action === "visit") {
      useServer(request.tmux);
      const asked = Promise.all(request.hosts.filter(canConnect).map(remote.askAgents));
      return Promise.race([asked, sleep(VISIT_MS)]).then(() => answer({ status: "done" }));
    }
    if (request.action === "register") return answer(remote.register(request));
    if (request.action === "forget") return answer({ status: remote.forget(request.host) ?? "forgotten" });
    if (request.action === "collect") return answer(remote.takeAnswers(request));
    // A proposal for a team waits for the user, see team.mjs. Each agent has at most one.
    if (request.action === "propose") {
      const { tmux, lead, from, dir, goal, team, there, members, repo, dirty, shared, worktree, workspace, companion } = request;
      const proposal = { id: state.next++, time: Date.now(), tmux, lead, from, dir, goal, team, there, members, repo, dirty, shared, worktree, workspace, companion };
      // A companion proposal (the integration team) and one of the leader do not replace each other.
      const replaced = (other) => other.tmux === tmux && other.lead === lead && Boolean(other.companion) === Boolean(companion);
      const old = state.proposals.filter(replaced);
      state.proposals = [...state.proposals.filter((other) => !replaced(other)), proposal];
      useServer(tmux);
      save();
      return answer({ id: proposal.id, replaced: old.map(({ id, team }) => ({ id, team })) });
    }
    if (request.action === "settle") {
      const proposal = state.proposals.find(({ id, tmux }) => id === request.id && tmux === request.tmux);
      state.proposals = state.proposals.filter((other) => other !== proposal);
      save();
      return answer({ proposal });
    }
    // A team is paused: what its agents ask or were asked is not answered any more.
    if (request.action === "drop") {
      const gone = ({ tmux, sender, target, delivering }) => tmux === request.tmux && !delivering && (request.panes.includes(sender) || request.panes.includes(target));
      state.jobs = state.jobs.filter((job) => !gone(job));
      state.questions = state.questions.filter((question) => !gone(question));
      save();
      return answer({ status: "dropped" });
    }
    // The user empties the list of questions waiting for an answer; messages still go out.
    if (request.action === "clear-waiting") {
      const before = state.questions.length;
      state.questions = state.questions.filter((question) => question.tmux !== request.tmux || !question.delivered || question.answered);
      save();
      return answer({ status: "cleared", count: before - state.questions.length });
    }
    if (request.action === "submit") return submit(request, answer);
    return answer({ status: "failed", detail: "unknown action" });
  };

  socketInode = await listen(handle);
  writeFileSync(file("daemon.pid"), `${process.pid}\n`);

  for (const job of state.jobs.filter((job) => job.delivering)) finish(job, "failed", "interrupted while typing; check the target pane");
  process.on("SIGTERM", stop);
  process.on("SIGINT", stop);
  setInterval(() => {
    let inode;
    try {
      inode = statSync(socketPath).ino;
    } catch {}
    if (inode !== socketInode) process.exit(0); // replaced by a newer daemon
    const version = updated();
    if (version === "missing") return stop(); // moved or deleted: the next message starts the right one
    if (version && busy.size === 0 && waiting.size === 0) {
      unlinkSync(socketPath); // updated on disk: hand over to the new version
      start();
      process.exit(0);
    }
    tick();
    remind();
    followServers(state.servers); // team windows that were sized without a client
  }, TICK_MS);
  let checked = Date.now();
  setInterval(async () => {
    // A new version of an agent may look different, see "self-check" in agent-msg.sh.
    if (state.servers.length && Date.now() - checked > SELF_CHECK_MS && process.env.AGENT_MSG_SELF_CHECK !== "0") {
      checked = Date.now();
      runScript({ tmux: state.servers[0] }, ["self-check"]);
    }
    for (const tmux of [...state.servers]) {
      if ((await runScript({ tmux }, ["alive"])).code !== 0) {
        state.servers = state.servers.filter((other) => other !== tmux);
        state.questions = state.questions.filter((question) => question.tmux !== tmux);
        state.proposals = state.proposals.filter((proposal) => proposal.tmux !== tmux);
        save();
      } else {
        await runScript({ tmux }, ["save-teams"]); // to open them again after a restart
        // What waits for a pane that is gone; if the panes cannot be listed, nothing is dropped.
        const [agents, all] = await Promise.all([runScript({ tmux }, ["agent-panes"]), tmuxOn(tmux, "list-panes", "-a", "-F", "#{pane_id}")]);
        if (agents.code === 0 && all.code === 0 && all.text) {
          const set = ({ text }) => new Set(text.split("\n").filter(Boolean));
          if (dropGone(state, tmux, set(agents), set(all))) save();
        }
      }
    }
    if (!state.servers.length && !state.jobs.length) stop();
  }, Number(process.env.AGENT_MSG_CHECK || 60) * 1000);
}

// --- client ---------------------------------------------------------------

const time = (value) => new Date(value).toLocaleString("sv-SE").slice(5, 16);

async function main([action, ...args]) {
  if (action === "run") return runDaemon();
  if (action === "bridge") return runBridge();
  if (action === "start") return start();
  if (action === "hosts") return console.log(JSON.stringify(await requestOrStart({ action, hosts: args, tmux: process.env.AGENT_MSG_TMUX })));
  if (action === "visit") return void (await requestOrStart({ action, hosts: args, tmux: process.env.AGENT_MSG_TMUX }));
  if (action === "forget") return void (await request({ action, host: args[0] }).catch(() => null));
  if (action === "clear-waiting") {
    const result = await request({ action, tmux: process.env.AGENT_MSG_TMUX }).catch(() => null); // no daemon: nothing waits
    return console.log(`Cleared ${result?.count ?? 0} question(s) waiting for an answer.`);
  }
  if (action === "asker" || action === "asked") {
    // Who asked question <id>, or who was asked. With a pane, check that it was the one asked.
    const [id, pane] = args;
    const question = readJson(file("queue.json"), {}).questions?.find((other) => String(other.id) === id && other.tmux === process.env.AGENT_MSG_TMUX);
    if (!question) throw new Error(`there is no question #${id}; see: agent-msg status`);
    if (action === "asked") return console.log(question.target);
    if (pane !== question.target) throw new Error(`question #${id} was sent to ${question.to} (${question.target}), not to ${pane}`);
    return console.log(question.sender);
  }
  if (action === "submit") {
    const [type, replyTo, raw, sender, target, from, to, route, host, address, via] = args;
    const body = readFileSync(0, "utf8");
    const result = await requestOrStart({ action, type, replyTo: Number(replyTo) || undefined, raw: Boolean(raw), sender, target, from, to, route, body, host: host || undefined, address, via: via || undefined, tmux: process.env.AGENT_MSG_TMUX });
    const wait = result.type === "question" ? "The reply arrives in your input box as a new message; do not wait or poll for it." : "No reply is expected.";
    const name = { question: "Question", reply: "Reply", notice: "Notice", user: "Message" }[result.type];
    if (result.status === "saved") return console.log(`${name} #${result.id} saved for ${result.to}, which collects it over SSH. ${wait}`);
    if (host && result.status === "delivered") return console.log(`${name} #${result.id} sent to ${to}${result.detail ? `, ${result.detail}` : ""}. ${wait}`);
    if (host && result.status === "queued") return console.log(`${name} #${result.id} queued: ${host} cannot be reached yet (${result.detail}). It is sent automatically, so do not send it again. ${wait}`);
    if (result.status === "delivered") return console.log(`${name} #${result.id} sent to ${to} (${target}). ${wait}`);
    if (result.status === "queued" && result.detail?.startsWith("stuck: "))
      return console.log(`${name} #${result.id} is in the input box of ${to} (${target}) but was not submitted (${result.detail.slice(7)}). agent-msg keeps pressing Enter, and tells you and the leader if it stays there, so do not send it again. ${wait}`);
    if (result.status === "queued")
      return console.log(`${name} #${result.id} queued: ${to} (${target}) is busy, in a dialog, or the user is typing there. It is delivered automatically, so do not send it again. ${wait}`);
    throw new Error(`not sent: ${result.detail}`);
  }
  if (action === "log") {
    const lines = (() => {
      try {
        return readFileSync(file("history.jsonl"), "utf8").trim().split("\n").filter(Boolean);
      } catch {
        return [];
      }
    })();
    if (!lines.length) return console.log("No messages yet.");
    for (const line of lines.slice(-(Number(args[0]) || 20))) {
      const entry = JSON.parse(line);
      console.log(`${time(entry.time)}  #${entry.id} ${entry.type ?? "message"}${entry.replyTo ? ` to #${entry.replyTo}` : ""}  ${entry.from} → ${entry.to}  ${entry.status}${entry.detail ? ` (${entry.detail})` : ""}`);
      if (entry.status !== "queued") console.log(entry.body.replace(/^/gm, "    "));
    }
    return;
  }
  const result = await request({ action }).catch(() => null);
  if (!result) return console.log("The daemon is not running; the next message starts it.");
  if (action === "stop") return console.log(`Daemon stopped.${result.queued ? ` ${result.queued} queued message(s) are kept for the next start.` : ""}`);
  console.log(`Daemon running: pid ${result.pid}, since ${time(result.started)}, ${result.jobs.length} message(s) queued.`);
  for (const job of result.jobs)
    console.log(`  #${job.id} ${job.type}  ${job.from} → ${job.to}  ${job.stuck ? `stuck since ${time(job.stuck.since)}: ${job.stuck.detail}` : `since ${time(job.created)}`}`);
  const open = result.questions.filter(isOpen);
  console.log(`${open.length} question(s) waiting for an answer.`);
  for (const question of open) console.log(`  #${question.id}  ${question.from} → ${question.to}  for ${Math.floor((Date.now() - question.delivered) / 60000)} min`);
  for (const [host, text] of Object.entries(result.problems ?? {})) console.log(`Cannot reach ${host}: ${text}`);
}

main(process.argv.slice(2)).catch((error) => {
  console.error(`agent-msg: ${error.message}`);
  process.exit(1);
});
