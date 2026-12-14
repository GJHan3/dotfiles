// The SSH connections to other machines. This side runs "agent-msg bridge" there (link), and the
// other side answers (runBridge).
import { spawn, execFile } from "node:child_process";
import { createInterface } from "node:readline";
import { requestOrStart, script, watchProgram } from "./common.mjs";

const SSH_CALL_MS = 30000;

// One SSH connection per machine, opened when needed. Each request is a line of JSON with a
// number, and the answer repeats that number.
export const links = new Map(); // host -> open connection
export const problems = new Map(); // host -> { text, until, delay } after a failed connection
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

export async function callHost(host, body) {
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

export const canConnect = (host) => links.has(host) || Date.now() >= (problems.get(host)?.until ?? 0);

// The other end of that connection. It ends with the connection, and also after an update of
// this program, such as a git pull: the next call then connects to the new version.
export function runBridge() {
  const updated = watchProgram();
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
      open--;
      if (updated() && !open) process.exit(0);
    });
  });
  input.on("close", () => process.exit(0));
}
