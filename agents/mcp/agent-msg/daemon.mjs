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
  let state = readJson(file("queue.json"), { next: 1, jobs: [], servers: [] });
  const waiting = new Map(); // job id -> function that answers the sender
  const busy = new Set(); // targets being delivered to right now
  let socketInode;

  const save = () => {
    writeFileSync(file("queue.json.tmp"), JSON.stringify(state));
    renameSync(file("queue.json.tmp"), file("queue.json"));
  };
  const record = (job, status, detail) => {
    const path = file("history.jsonl");
    const { id, from, to, body } = job;
    appendFileSync(path, `${JSON.stringify({ time: new Date().toISOString(), id, from, to, status, detail, body })}\n`);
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
      // Remember the attempt first: after a crash, never type the same message twice.
      job.delivering = true;
      save();
      const { code, text } = await runScript(job, ["deliver", job.sender, job.target], job.text);
      job.delivering = false;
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
  const stop = () => {
    try {
      if (statSync(socketPath).ino === socketInode) unlinkSync(socketPath);
    } catch {}
    process.exit(0);
  };

  const handle = (request, answer) => {
    if (request.action === "status") return answer({ pid: process.pid, started, jobs: state.jobs.map(({ id, from, to, created }) => ({ id, from, to, created })) });
    if (request.action === "stop") {
      answer({ status: "stopped", queued: state.jobs.length });
      return setTimeout(stop, 50);
    }
    if (request.action !== "submit") return answer({ status: "failed", detail: "unknown action" });
    const { sender, target, from, to, text, body, tmux } = request;
    const job = { id: state.next++, created: Date.now(), key: `${tmux} ${target}`, sender, target, from, to, text, body, tmux };
    state.jobs.push(job);
    if (!state.servers.includes(tmux)) state.servers.push(tmux);
    save();
    waiting.set(job.id, (result) => answer({ id: job.id, ...result }));
    setTimeout(() => {
      if (!waiting.delete(job.id)) return;
      record(job, "queued", "");
      answer({ id: job.id, status: "queued" });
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
  }, TICK_MS);
  setInterval(async () => {
    for (const tmux of [...state.servers]) {
      if ((await runScript({ tmux }, ["alive"])).code !== 0) state.servers = state.servers.filter((other) => other !== tmux);
    }
    if (!state.servers.length && !state.jobs.length) stop();
  }, Number(process.env.AGENT_MSG_CHECK || 60) * 1000);
}

// --- client ---------------------------------------------------------------

function start() {
  mkdirSync(stateDir, { recursive: true, mode: 0o700 });
  chmodSync(stateDir, 0o700);
  // The daemon outlives the agent that starts it, so do not hand it that agent's environment.
  const keep = ["HOME", "USER", "PATH", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "XDG_STATE_HOME", "AGENT_MSG_STATE_DIR", "AGENT_MSG_EXPIRE", "AGENT_MSG_CHECK"];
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
  if (action === "submit") {
    const [sender, target, from, to] = args;
    const [body, text] = readFileSync(0, "utf8").split("\0");
    const result = await requestOrStart({ action, sender, target, from, to, body, text, tmux: process.env.AGENT_MSG_TMUX });
    const wait = "A reply, if any, arrives in your input box; do not wait or poll for it.";
    if (result.status === "delivered") return console.log(`Sent to ${to} (${target}). ${wait}`);
    if (result.status === "queued")
      return console.log(`Queued as message ${result.id}: ${to} (${target}) is busy, in a dialog, or the user is typing there. It is delivered automatically, so do not send it again. ${wait}`);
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
      console.log(`${time(entry.time)}  #${entry.id}  ${entry.from} → ${entry.to}  ${entry.status}${entry.detail ? ` (${entry.detail})` : ""}`);
      if (entry.status !== "queued") console.log(entry.body.replace(/^/gm, "    "));
    }
    return;
  }
  const result = await request({ action }).catch(() => null);
  if (!result) return console.log("The daemon is not running; the next message starts it.");
  if (action === "stop") return console.log(`Daemon stopped.${result.queued ? ` ${result.queued} queued message(s) are kept for the next start.` : ""}`);
  console.log(`Daemon running: pid ${result.pid}, since ${time(result.started)}, ${result.jobs.length} message(s) queued.`);
  for (const job of result.jobs) console.log(`  #${job.id}  ${job.from} → ${job.to}  since ${time(job.created)}`);
}

main(process.argv.slice(2)).catch((error) => {
  console.error(`agent-msg: ${error.message}`);
  process.exit(1);
});
