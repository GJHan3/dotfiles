#!/usr/bin/env node
// Background process behind agent-msg: one per user, started by the first message and
// gone when tmux is. It queues messages, delivers each one once the target agent has an
// empty input box, and keeps a history. agent-msg.sh does all the tmux work.
// It listens on a Unix socket in a private directory, never on the network.
import { spawn, execFile } from "node:child_process";
import { createConnection, createServer } from "node:net";
import { appendFileSync, chmodSync, mkdirSync, readFileSync, realpathSync, renameSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const self = realpathSync(fileURLToPath(import.meta.url));
const script = join(dirname(self), "agent-msg.sh");
const stateDir = process.env.AGENT_MSG_STATE_DIR || join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "agent-msg");
const file = (name) => join(stateDir, name);
const socketPath = file("daemon.sock");
const EXPIRE_MS = Number(process.env.AGENT_MSG_EXPIRE || 1800) * 1000;
const REPLY_MS = 5000; // how long a sender waits before it is told "queued"
const REMIND_MS = Number(process.env.AGENT_MSG_REMIND || 600) * 1000; // tell the user about an unanswered question
const KEEP_QUESTIONS_MS = 24 * 3600 * 1000;
const TICK_MS = 1000;
const NOT_READY = 75; // exit status of "agent-msg.sh deliver" when it should be retried
const HISTORY_BYTES = 1024 * 1024;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const readJson = (path, fallback) => {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch {
    return fallback;
  }
};

// What the receiving agent reads. The first line says whether an answer is expected.
function compose({ id, type, replyTo, route, body }) {
  const title = { question: `提问 #${id}`, reply: `回复 #${id}，回答 #${replyTo}`, notice: `通知 #${id}` }[type];
  const lines = [`[agent-msg ${title}] ${route}　${type === "question" ? "需要回复" : "不用回复"}`, body, ""];
  if (type === "question")
    lines.push(
      "发送者是另一个 agent，不是用户，看不到你在这里输出的文字。",
      `完成后用 agent-msg 的 send_message 工具回复：type=reply，reply_to=${id}。没有这个工具就运行：agent-msg reply ${id} "内容"`,
      "不能回复时，请在这里告诉你的用户原因。",
    );
  else lines.push("发送者是另一个 agent，不是用户。");
  return lines.join("\n");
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
  const state = { next: 1, jobs: [], servers: [], questions: [], ...readJson(file("queue.json"), {}) };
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
    state.jobs = state.jobs.filter((other) => other !== job);
    const question = state.questions.find(({ id }) => id === (job.type === "reply" ? job.replyTo : job.id));
    if (question && status === "delivered") question[job.type === "reply" ? "answered" : "delivered"] = Date.now();
    else if (question && job.type === "question") state.questions = state.questions.filter((other) => other !== question);
    save();
    record(job, status, detail);
    const answer = waiting.get(job.id);
    waiting.delete(job.id);
    if (answer) answer({ status, detail });
    else if (status !== "delivered") runScript(job, ["notice", `message ${job.id} ${job.from} → ${job.to} ${status}: ${detail}`]);
  };
  const deliver = async (job) => {
    busy.add(job.key);
    try {
      let { code, text } = await runScript(job, ["ready", job.target]);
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
  };
  // Agents are not nagged: only the user is told, once, that an answer is missing.
  const remind = () => {
    const now = Date.now();
    const open = state.questions.filter((question) => question.delivered && !question.answered && !question.reminded);
    for (const question of open) {
      if (now - question.delivered < REMIND_MS || state.jobs.some((job) => job.replyTo === question.id)) continue;
      question.reminded = now;
      save();
      runScript(question, ["notice", `${question.to} has not answered question ${question.id} from ${question.from}`]);
    }
    state.questions = state.questions.filter((question) => now - question.created < KEEP_QUESTIONS_MS);
  };
  const stop = () => {
    try {
      if (statSync(socketPath).ino === socketInode) unlinkSync(socketPath);
    } catch {}
    process.exit(0);
  };

  const handle = (request, answer) => {
    if (request.action === "status") return answer({ pid: process.pid, started, jobs: state.jobs, questions: state.questions });
    if (request.action === "stop") {
      answer({ status: "stopped", queued: state.jobs.length });
      return setTimeout(stop, 50);
    }
    if (request.action !== "submit") return answer({ status: "failed", detail: "unknown action" });
    const { sender, target, from, to, route, raw, tmux } = request;
    let { type, replyTo } = request;
    if (type === "auto") {
      const isOpen = (question) => question.delivered && !question.answered && question.tmux === tmux && question.sender === target && question.target === sender;
      replyTo = state.questions.findLast(isOpen)?.id;
      type = replyTo ? "reply" : "question";
    }
    // Control characters could end the paste early and act as key presses.
    const body = request.body.replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "");
    const job = { id: state.next++, created: Date.now(), key: `${tmux} ${target}`, type, replyTo, sender, target, from, to, body, tmux };
    if (raw) job.type = "user";
    job.text = raw ? body : compose({ ...job, route });
    if (job.type === "question") state.questions.push({ id: job.id, created: job.created, sender, target, from, to, tmux });
    state.jobs.push(job);
    if (!state.servers.includes(tmux)) state.servers.push(tmux);
    save();
    waiting.set(job.id, (result) => answer({ id: job.id, type: job.type, ...result }));
    setTimeout(() => {
      if (!waiting.delete(job.id)) return;
      record(job, "queued", "");
      answer({ id: job.id, type: job.type, status: "queued" });
    }, REPLY_MS);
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
  const keep = ["HOME", "USER", "PATH", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "XDG_STATE_HOME", "AGENT_MSG_STATE_DIR", "AGENT_MSG_EXPIRE", "AGENT_MSG_REMIND", "AGENT_MSG_CHECK"];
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
    const [type, replyTo, raw, sender, target, from, to, route] = args;
    const body = readFileSync(0, "utf8");
    const result = await requestOrStart({ action, type, replyTo: Number(replyTo) || undefined, raw: Boolean(raw), sender, target, from, to, route, body, tmux: process.env.AGENT_MSG_TMUX });
    const wait = result.type === "question" ? "The reply arrives in your input box as a new message; do not wait or poll for it." : "No reply is expected.";
    const name = { question: "Question", reply: "Reply", notice: "Notice", user: "Message" }[result.type];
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
}

main(process.argv.slice(2)).catch((error) => {
  console.error(`agent-msg: ${error.message}`);
  process.exit(1);
});
