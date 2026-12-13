#!/usr/bin/env node
// Background process behind agent-msg: one per user, started by the first message and
// gone when tmux is. It queues messages, delivers each one once the target agent has an
// empty input box, and keeps a history. agent-msg.sh does all the tmux work.
// It listens on a Unix socket in a private directory, never on the network. Agents on another
// machine are reached over SSH: this daemon runs "agent-msg bridge" there, hands over the
// questions, and collects the answers. The other machine cannot start a conversation here.
import { spawn, execFile } from "node:child_process";
import { createConnection, createServer } from "node:net";
import { appendFileSync, chmodSync, mkdirSync, readFileSync, realpathSync, renameSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { createInterface } from "node:readline";
import { homedir, hostname } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const self = realpathSync(fileURLToPath(import.meta.url));
const script = join(dirname(self), "agent-msg.sh");
const stateDir = process.env.AGENT_MSG_STATE_DIR || join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "agent-msg");
const file = (name) => join(stateDir, name);
const socketPath = file("daemon.sock");
const PROTOCOL = 2; // raise it when the lines sent between two machines change; agent-msg.sh compares it
const EXPIRE_MS = Number(process.env.AGENT_MSG_EXPIRE || 1800) * 1000;
const REPLY_MS = 5000; // how long a sender waits before it is told "queued"
const REMIND_MS = Number(process.env.AGENT_MSG_REMIND || 600) * 1000; // tell the user about an unanswered question
const KEEP_QUESTIONS_MS = 24 * 3600 * 1000;
const TICK_MS = 1000;
const NOT_READY = 75; // exit status of "agent-msg.sh deliver" when it should be retried
const HISTORY_BYTES = 1024 * 1024;
const SSH_REPLY_MS = 20000; // like REPLY_MS, for another machine
const SSH_CALL_MS = 30000;
const SSH_IDLE_MS = 300000;
const COLLECT_MS = 3000; // how often to ask another machine for answers
const VISIT_MS = 10000; // how long a lookup waits for the machines behind ssh panes; only connecting takes long
const LIST_MS = 1500; // how often to ask another machine for its agents, for the sidebar
const BODY_CHARS = 100000;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const readJson = (path, fallback) => {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch {
    return fallback;
  }
};

// What the receiving agent reads. The first line says whether an answer is expected.
function compose({ id, type, replyTo, route, body, machine }) {
  const title = { question: `提问 #${id}`, reply: `回复 #${id}，回答 #${replyTo}`, notice: `通知 #${id}` }[type];
  const lines = [`[agent-msg ${title}] ${route}　${type === "question" ? "需要回复" : "不用回复"}`, body, ""];
  if (type === "question")
    lines.push(
      `发送者是${machine ? `另一台机器（${machine}）上的` : "另一个"} agent，不是用户，看不到你在这里输出的文字。`,
      `完成后用 agent-msg 的 send_message 工具回复：type=reply，reply_to=${id}。没有这个工具就运行：agent-msg reply ${id} "内容"`,
      "不能回复时，请在这里告诉你的用户原因。",
    );
  else lines.push(`发送者是${machine ? `另一台机器（${machine}）上的` : "另一个"} agent，不是用户。`);
  return lines.join("\n");
}

// Control characters could end the paste early and act as key presses.
const cleanBody = (text) => String(text).slice(0, BODY_CHARS).replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "");

// --- other machines -------------------------------------------------------

// One SSH connection per machine, opened when needed. Each request is a line of JSON with a
// number, and the answer repeats that number.
const links = new Map(); // host -> open connection
const problems = new Map(); // host -> { text, until, delay } after a failed connection
const preparing = new Map(); // host -> promise while agent-msg there is compared and updated

function failed(host, text, worked) {
  const delay = worked ? 2000 : Math.min((problems.get(host)?.delay ?? 1000) * 2, 60000);
  problems.set(host, { text, delay, until: Date.now() + delay });
}

function prepare(host) {
  if (!preparing.has(host)) {
    const work = new Promise((resolve, reject) =>
      execFile(script, ["install", host], { timeout: 60000 }, (error, stdout, stderr) => {
        preparing.delete(host);
        if (!error) return resolve();
        const problem = new Error(stderr.trim().replace(/^agent-msg: /, "") || `no answer from ${host}`);
        problem.fatal = error.code === 3; // a program is missing there
        failed(host, problem.message);
        reject(problem);
      }),
    );
    preparing.set(host, work);
  }
  return preparing.get(host);
}

async function callHost(host, body) {
  if (!links.has(host)) await prepare(host);
  return link(host).call(body);
}

function link(host) {
  if (links.has(host)) return links.get(host);
  const options = ["BatchMode=yes", "ConnectTimeout=10", "ServerAliveInterval=15", "ServerAliveCountMax=3", "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes"];
  const child = spawn("ssh", ["-T", ...options.flatMap((option) => ["-o", option]), "--", host, "~/.local/bin/agent-msg bridge"], { stdio: ["pipe", "pipe", "pipe"] });
  const calls = new Map();
  let count = 0;
  let worked = false;
  let errors = "";
  const connection = {
    used: Date.now(),
    calls,
    close: () => child.stdin.end(),
    call: (body) =>
      new Promise((resolve, reject) => {
        const number = ++count;
        const timer = setTimeout(() => child.kill(), SSH_CALL_MS); // "close" rejects the call
        calls.set(number, { reject, resolve: (value) => (clearTimeout(timer), resolve(value)), timer });
        child.stdin.write(`${JSON.stringify({ ...body, number })}\n`);
      }),
  };
  links.set(host, connection);
  child.stdin.on("error", () => {});
  child.stderr.setEncoding("utf8").on("data", (chunk) => (errors = (errors + chunk).slice(-2000)));
  createInterface({ input: child.stdout }).on("line", (text) => {
    let answer;
    try {
      answer = JSON.parse(text);
    } catch {
      return; // printed by a shell startup file
    }
    const call = calls.get(answer?.number);
    if (!call) return;
    calls.delete(answer.number);
    worked = true;
    problems.delete(host);
    connection.used = Date.now();
    call.resolve(answer);
  });
  const closed = (code) => {
    if (links.get(host) === connection) links.delete(host);
    if (!calls.size) return;
    const error = new Error(errors.trim().split("\n").pop() || `the SSH connection to ${host} closed`);
    // 255 comes from ssh itself. Anything else means that the program there cannot answer.
    error.fatal = !worked && typeof code === "number" && code !== 255;
    if (error.fatal) error.message = `agent-msg on ${host} is missing or too old (${error.message})`;
    failed(host, error.message, worked);
    for (const { reject, timer } of calls.values()) {
      clearTimeout(timer);
      reject(error);
    }
    calls.clear();
  };
  child.on("error", (error) => ((errors = error.message), closed(255)));
  child.on("close", closed);
  return connection;
}

const canConnect = (host) => links.has(host) || Date.now() >= (problems.get(host)?.until ?? 0);

// The other end of that connection. It ends with the connection, and also after an update of
// this program, such as a git pull: the next call then connects to the new version.
function runBridge() {
  const version = () => {
    try {
      return statSync(self).mtimeMs;
    } catch {
      return 0;
    }
  };
  const startedWith = version();
  let open = 0;
  const answer = async ({ action, peer, machine, id, from, target, body, done, place, kind }) => {
    if (action === "collect") return requestOrStart({ action, peer, done });
    if (action === "register") return requestOrStart({ action, peer, machine, id, from, place, kind, body });
    const env = { ...process.env, AGENT_MSG_LOCAL: "1" }; // not those that this machine reaches through ssh
    const ask = (...args) =>
      new Promise((resolve) => execFile(script, args, { timeout: 20000, env }, (error, stdout, stderr) => resolve({ error, text: error ? stderr.trim().replace(/^agent-msg: /, "") : stdout })));
    if (action === "agents") {
      const [{ error, text }, visitors] = await Promise.all([ask("list", "--all"), ask("visitors")]);
      return { ...(error ? { list: "", detail: text } : { list: text }), visitors: visitors.error ? "" : visitors.text };
    }
    if (action !== "submit") return { status: "failed", detail: "unknown action" };
    const { error, text } = await ask("address", target);
    if (error) return { status: "failed", detail: text || error.message };
    const [tmux, pane, label, name] = text.trimEnd().split("\t");
    const route = `${from}（${machine}）→ ${name}（${pane}）`;
    const result = await requestOrStart({ action, type: "question", sender: `remote:${peer}`, target: pane, from: `${machine}/${from}`, to: label, route, body, tmux, remote: { peer, id, machine } });
    return { ...result, to: label };
  };
  const input = createInterface({ input: process.stdin });
  input.on("line", async (text) => {
    let number;
    let result;
    open++;
    try {
      const message = JSON.parse(text);
      number = message.number;
      result = await answer(message);
    } catch (error) {
      result = { status: "failed", detail: error.message };
    }
    process.stdout.write(`${JSON.stringify({ ...result, number })}\n`, () => {
      if (!--open && version() !== startedWith) process.exit(0);
    });
  });
  input.on("close", () => process.exit(0));
}

// --- daemon ---------------------------------------------------------------

async function runDaemon() {
  process.umask(0o077);
  const started = Date.now();
  const codeTime = statSync(self).mtimeMs;
  const codeChanged = () => {
    try {
      return statSync(self).mtimeMs !== codeTime;
    } catch {
      return stop(); // moved or deleted: the next message starts the right one
    }
  };
  const state = { next: 1, jobs: [], servers: [], questions: [], outbox: [], ...readJson(file("queue.json"), {}) };
  state.peer ??= randomUUID(); // how other machines recognise this one
  const machine = hostname().split(".")[0].replace(/[^\w-]/g, "") || "ssh";
  const collecting = new Map(); // host -> when answers were last asked for
  const waiting = new Map(); // job id -> function that answers the sender
  const busy = new Set(); // targets being delivered to right now
  let socketInode;

  const save = () => {
    writeFileSync(file("queue.json.tmp"), JSON.stringify(state));
    renameSync(file("queue.json.tmp"), file("queue.json"));
  };
  const record = (job, status, detail) => {
    const path = file("history.jsonl");
    const { id, type, replyTo, from, to, body } = job;
    appendFileSync(path, `${JSON.stringify({ time: new Date().toISOString(), id, type, replyTo, from, to, status, detail, body })}\n`);
    if (statSync(path).size > HISTORY_BYTES) {
      const lines = readFileSync(path, "utf8").split("\n");
      writeFileSync(`${path}.tmp`, lines.slice(Math.floor(lines.length / 2)).join("\n"));
      renameSync(`${path}.tmp`, path);
    }
  };
  const runScript = (job, args, input) =>
    new Promise((resolve) => {
      const env = { ...process.env, TMUX: job.tmux };
      delete env.TMUX_PANE;
      const child = execFile(script, args, { env, timeout: 30000 }, (error, stdout, stderr) =>
        resolve({ code: error ? (typeof error.code === "number" ? error.code : 1) : 0, text: `${stdout}${stderr}`.trim().replace(/^agent-msg: /, "") }),
      );
      child.stdin.on("error", () => {});
      child.stdin.end(input ?? "");
    });
  const finish = (job, status, detail) => {
    if (!state.jobs.includes(job)) return; // the user turned off that machine meanwhile
    state.jobs = state.jobs.filter((other) => other !== job);
    const question = state.questions.find(({ id }) => id === (job.type === "reply" ? job.replyTo : job.id));
    if (question && status === "delivered") question[job.type === "reply" ? "answered" : "delivered"] = Date.now();
    else if (question && job.type === "question") state.questions = state.questions.filter((other) => other !== question);
    save();
    record(job, status, detail);
    const answer = waiting.get(job.id);
    waiting.delete(job.id);
    if (answer) answer({ status, detail });
    else if (status !== "delivered" && job.remote) state.outbox.push({ key: randomUUID(), time: Date.now(), ...job.remote, failed: detail });
    else if (status !== "delivered") runScript(job, ["notice", `message ${job.id} ${job.from} → ${job.to} ${status}: ${detail}`]);
  };
  // Hand a question to another machine. Repeating this is safe: it recognises the number.
  const deliverRemote = async (job) => {
    if (!canConnect(job.host)) return;
    busy.add(job.key);
    try {
      const question = state.questions.find(({ id }) => id === job.id);
      const result = await callHost(job.host, { action: "submit", peer: state.peer, machine, id: job.id, from: job.from, target: job.address, body: job.body });
      if (result.to) job.to = question.to = `${job.host}/${cleanBody(result.to)}`;
      if (result.status === "delivered") finish(job, "delivered", "");
      else if (result.status === "queued") finish(job, "delivered", `waiting on ${job.host} until the agent is free`);
      else finish(job, "failed", cleanBody(result.detail ?? "no reason given"));
    } catch (error) {
      if (error.fatal) finish(job, "failed", error.message);
      else if (Date.now() - job.created > EXPIRE_MS) finish(job, "expired", error.message);
    } finally {
      busy.delete(job.key);
    }
  };
  // Fetch answers. Only an open question to that very machine accepts one.
  const collect = async (host) => {
    collecting.set(host, Infinity);
    try {
      let done = [];
      do {
        const { items = [] } = await callHost(host, { action: "collect", peer: state.peer, done });
        done = items.map((item) => item.key);
        for (const item of items) {
          const question = state.questions.find((other) => other.id === item.id && other.host === host && !other.received);
          if (!question) continue;
          question.received = Date.now();
          const { sender, from, to, tmux } = question;
          if (item.failed !== undefined) {
            state.questions = state.questions.filter((other) => other !== question);
            const detail = cleanBody(item.failed);
            record({ ...question, type: "question", body: "" }, "failed", detail);
            runScript(question, ["notice", `message ${question.id} ${from} → ${to} failed: ${detail}`]);
            continue;
          }
          const body = cleanBody(item.body);
          const job = { id: state.next++, created: Date.now(), key: `${tmux} ${sender}`, type: "reply", replyTo: question.id, sender: "", target: sender, from: to, to: from, body, tmux };
          job.text = compose({ ...job, machine: host, route: `${to} → ${from}（${sender}）` });
          state.jobs.push(job);
        }
        save(); // before the other machine forgets them
      } while (done.length);
    } catch {
    } finally {
      collecting.set(host, Date.now());
    }
  };
  // What the sidebar shows about another machine. It gets the last known list at once.
  const lists = new Map(); // host -> { list, time, asking }
  const askAgents = (host) => {
    const entry = lists.get(host) ?? { time: 0 };
    lists.set(host, entry);
    entry.asking ??= callHost(host, { action: "agents" })
      .then(({ list, visitors }) => ((entry.list = cleanBody(list ?? "")), (entry.visitors = cleanBody(visitors ?? "")), markVisitors(host, entry)))
      .catch(() => (entry.list = entry.visitors = undefined)) // the marks stay: a lost connection does not mean that they quit
      .finally(() => ((entry.asking = undefined), (entry.time = Date.now())));
    return entry.asking;
  };
  // Agents there that were opened through ssh from a pane here: pane -> kind.
  const visitorsFrom = (visitors, tmux) =>
    new Map([...(visitors ?? "").matchAll(/^agent (\d+):(%\d+) (claude|codex|agy)$/gm)].filter(([, pid]) => pid === tmux.split(",").at(-2)).map(([, , pane, kind]) => [pane, kind]));
  const markVisitors = async (host, entry) => {
    for (const tmux of state.servers) {
      const found = [...visitorsFrom(entry.visitors, tmux)].map(([pane, kind]) => `${pane}=${kind}`);
      if (found.length || !entry.unmarked?.has(tmux)) await runScript({ tmux }, ["mark-ssh", host, ...found]);
      entry.unmarked ??= new Set();
      entry.unmarked[found.length ? "delete" : "add"](tmux);
    }
  };
  const agentsOn = (host) => {
    const entry = lists.get(host) ?? { time: 0 };
    if (!entry.asking && canConnect(host) && Date.now() - entry.time > LIST_MS) askAgents(host);
    return { list: entry.list, visitors: entry.visitors, problem: problems.get(host)?.text };
  };
  const forget = (host) => {
    links.get(host)?.close();
    problems.delete(host);
    lists.delete(host);
    for (const tmux of state.servers) runScript({ tmux }, ["mark-ssh", host]);
    for (const job of state.jobs.filter((job) => job.host === host || job.via === host)) finish(job, "failed", `${host} was turned off`);
    state.questions = state.questions.filter((question) => question.host !== host);
    save();
  };
  // Before typing into an ssh pane: is the agent still there? A question is registered on
  // that machine, which gives it the number for the answer.
  const prepareVisitor = async (job) => {
    const { visitors } = await callHost(job.via, { action: "agents" });
    const kind = visitorsFrom(visitors, job.tmux).get(job.target);
    if (!kind) return { code: 1, text: `the agent in ${job.target} is gone` };
    if (job.type !== "question") return { code: 0 };
    const place = `${job.tmux.split(",").at(-2)}:${job.target}`;
    const { question } = await callHost(job.via, { action: "register", peer: state.peer, machine, id: job.id, from: job.from, place, kind, body: job.body });
    if (!question) return { code: 1, text: `agent-msg on ${job.via} is too old; update it there` };
    job.text = compose({ ...job, id: question, machine });
    return { code: 0 };
  };
  const deliver = async (job) => {
    if (job.host) return deliverRemote(job);
    busy.add(job.key);
    try {
      let { code, text } = await runScript(job, ["ready", job.target]);
      if (code === 0 && job.via)
        ({ code, text } = await prepareVisitor(job).catch((error) => ({ code: error.fatal ? 1 : NOT_READY, text: error.message })));
      if (code === 0) {
        // Remember the attempt first: after a crash, never type the same message twice.
        job.delivering = true;
        save();
        ({ code, text } = await runScript(job, ["deliver", job.sender, job.target], job.text));
        job.delivering = false;
      }
      if (code === 0) finish(job, "delivered", "");
      else if (code !== NOT_READY) finish(job, "failed", text);
      else if (Date.now() - job.created > EXPIRE_MS) finish(job, "expired", "the agent never had an empty input box");
      else save();
    } finally {
      busy.delete(job.key);
    }
  };
  const tick = () => {
    const seen = new Set(busy);
    for (const job of [...state.jobs]) {
      if (seen.has(job.key)) continue; // keep the order for each target
      seen.add(job.key);
      deliver(job);
    }
    const hosts = new Set(state.questions.filter((question) => question.host && question.delivered && !question.received).map(({ host }) => host));
    for (const host of hosts) if (canConnect(host) && Date.now() - (collecting.get(host) ?? 0) > COLLECT_MS) collect(host);
    for (const [host, connection] of links) if (!hosts.has(host) && !connection.calls.size && Date.now() - connection.used > SSH_IDLE_MS) connection.close();
  };
  // Agents are not nagged: only the user is told, once, that an answer is missing.
  const remind = () => {
    const now = Date.now();
    const open = state.questions.filter((question) => question.delivered && !question.answered && !question.reminded && question.tmux !== "ssh");
    for (const question of open) {
      if (now - question.delivered < REMIND_MS || state.jobs.some((job) => job.replyTo === question.id)) continue;
      question.reminded = now;
      save();
      runScript(question, ["notice", `${question.to} has not answered question ${question.id} from ${question.from}`]);
    }
    state.questions = state.questions.filter((question) => now - question.created < KEEP_QUESTIONS_MS);
    state.outbox = state.outbox.filter((item) => now - item.time < KEEP_QUESTIONS_MS);
  };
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
    if (request.action === "status") return answer({ pid: process.pid, started, jobs: state.jobs, questions: state.questions, problems: Object.fromEntries([...problems].map(([host, { text }]) => [host, text])) });
    if (request.action === "stop") {
      answer({ status: "stopped", queued: state.jobs.length });
      return setTimeout(stop, 50);
    }
    if (request.action === "hosts") {
      if (!state.servers.includes(request.tmux)) state.servers.push(request.tmux);
      return answer(Object.fromEntries(request.hosts.map((host) => [host, agentsOn(host)])));
    }
    if (request.action === "visit") {
      if (!state.servers.includes(request.tmux)) state.servers.push(request.tmux);
      const asked = Promise.all(request.hosts.filter(canConnect).map(askAgents));
      return Promise.race([asked, sleep(VISIT_MS)]).then(() => answer({ status: "done" }));
    }
    if (request.action === "register") {
      // Another machine types this question into an agent here that runs without tmux.
      const { peer, machine, id, from, place, kind, body } = request;
      if (!/^\d+:%\d+$/.test(place)) return answer({ status: "failed", detail: "bad pane" });
      let question = state.questions.find((other) => other.remote?.peer === peer && other.remote.id === id);
      if (!question) {
        question = { id: state.next++, created: Date.now(), delivered: Date.now(), sender: `remote:${peer}`, target: `ssh:${place}`, from: `${machine}/${from}`, to: `ssh:${kind}`, tmux: "ssh", remote: { peer, id, machine } };
        state.questions.push(question);
        save();
        record({ ...question, type: "question", body: cleanBody(body) }, "delivered", "");
      }
      return answer({ question: question.id });
    }
    if (request.action === "forget") return answer({ status: forget(request.host) ?? "forgotten" });
    if (request.action === "collect") {
      state.outbox = state.outbox.filter((item) => item.peer !== request.peer || !request.done?.includes(item.key));
      if (request.done?.length) save();
      return answer({ items: state.outbox.filter((item) => item.peer === request.peer) });
    }
    if (request.action !== "submit") return answer({ status: "failed", detail: "unknown action" });
    const { sender, target, from, to, route, raw, tmux, host, address, remote, via } = request;
    let { type, replyTo } = request;
    if (type === "auto") {
      const isOpen = (question) => question.delivered && !question.answered && question.tmux === tmux && question.sender === target && question.target === sender;
      replyTo = state.questions.findLast(isOpen)?.id;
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
    job.text = raw ? body : compose({ ...job, route, machine: remote?.machine });
    if (job.type === "question") state.questions.push({ id: job.id, created: job.created, sender, target, from, to, tmux, host: host ?? via, remote });
    state.jobs.push(job);
    if (!state.servers.includes(tmux)) state.servers.push(tmux);
    save();
    waiting.set(job.id, (result) => answer({ id: job.id, type: job.type, ...result }));
    setTimeout(() => {
      if (!waiting.delete(job.id)) return;
      record(job, "queued", "");
      answer({ id: job.id, type: job.type, status: "queued", detail: host && (problems.get(host)?.text ?? "no answer yet") });
    }, host ? SSH_REPLY_MS : REPLY_MS);
    tick();
  };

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
  const listen = () => new Promise((resolve, reject) => server.once("error", reject).listen(socketPath, resolve));
  try {
    await listen();
  } catch (error) {
    if (error.code !== "EADDRINUSE") throw error;
    if (await request({ action: "status" }).catch(() => null)) process.exit(0); // another one is running
    unlinkSync(socketPath); // left over from a crash
    await listen();
  }
  chmodSync(socketPath, 0o600);
  socketInode = statSync(socketPath).ino;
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
    if (busy.size === 0 && waiting.size === 0 && codeChanged()) {
      unlinkSync(socketPath); // updated on disk: hand over to the new version
      start();
      process.exit(0);
    }
    tick();
    remind();
  }, TICK_MS);
  setInterval(async () => {
    for (const tmux of [...state.servers]) {
      if ((await runScript({ tmux }, ["alive"])).code !== 0) {
        state.servers = state.servers.filter((other) => other !== tmux);
        state.questions = state.questions.filter((question) => question.tmux !== tmux);
        save();
      }
    }
    if (!state.servers.length && !state.jobs.length) stop();
  }, Number(process.env.AGENT_MSG_CHECK || 60) * 1000);
}

// --- client ---------------------------------------------------------------

function start() {
  mkdirSync(stateDir, { recursive: true, mode: 0o700 });
  chmodSync(stateDir, 0o700);
  // The daemon outlives the agent that starts it, so do not hand it that agent's environment.
  const keep = ["HOME", "USER", "PATH", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "XDG_STATE_HOME", "SSH_AUTH_SOCK", "AGENT_MSG_STATE_DIR", "AGENT_MSG_EXPIRE", "AGENT_MSG_REMIND", "AGENT_MSG_CHECK"];
  const env = Object.fromEntries(keep.filter((name) => process.env[name]).map((name) => [name, process.env[name]]));
  spawn(process.execPath, [self, "run"], { cwd: "/", env, detached: true, stdio: "ignore" }).unref();
}

function request(body) {
  return new Promise((resolve, reject) => {
    const connection = createConnection(socketPath);
    let data = "";
    connection.setEncoding("utf8");
    connection.on("connect", () => connection.write(`${JSON.stringify(body)}\n`));
    connection.on("data", (chunk) => (data += chunk));
    connection.on("error", reject);
    connection.on("close", () => (data ? resolve(JSON.parse(data)) : reject(new Error("no answer from the daemon"))));
  });
}

async function requestOrStart(body) {
  for (let attempt = 0; ; attempt++) {
    try {
      return await request(body);
    } catch (error) {
      // Only a refused connection proves that the message was not taken.
      if (!["ENOENT", "ECONNREFUSED"].includes(error.code) || attempt >= 50) throw error;
      if (attempt % 20 === 0) start();
      await sleep(100);
    }
  }
}

const time = (value) => new Date(value).toLocaleString("sv-SE").slice(5, 16);

async function main([action, ...args]) {
  if (action === "run") return runDaemon();
  if (action === "bridge") return runBridge();
  if (action === "start") return start();
  if (action === "hosts") return console.log(JSON.stringify(await requestOrStart({ action, hosts: args, tmux: process.env.AGENT_MSG_TMUX })));
  if (action === "visit") return void (await requestOrStart({ action, hosts: args, tmux: process.env.AGENT_MSG_TMUX }));
  if (action === "forget") return void (await request({ action, host: args[0] }).catch(() => null));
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
  for (const job of result.jobs) console.log(`  #${job.id} ${job.type}  ${job.from} → ${job.to}  since ${time(job.created)}`);
  const open = result.questions.filter((question) => question.delivered && !question.answered);
  console.log(`${open.length} question(s) waiting for an answer.`);
  for (const question of open) console.log(`  #${question.id}  ${question.from} → ${question.to}  for ${Math.floor((Date.now() - question.delivered) / 60000)} min`);
  for (const [host, text] of Object.entries(result.problems ?? {})) console.log(`Cannot reach ${host}: ${text}`);
}

main(process.argv.slice(2)).catch((error) => {
  console.error(`agent-msg: ${error.message}`);
  process.exit(1);
});
