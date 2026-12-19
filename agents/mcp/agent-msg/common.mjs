// What the parts of the background process share: paths, small helpers, and the client side of
// its socket. daemon.mjs tells what the process does.
import { spawn } from "node:child_process";
import { createConnection } from "node:net";
import { chmodSync, mkdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const directory = dirname(realpathSync(fileURLToPath(import.meta.url)));
export const script = join(directory, "agent-msg.sh");
export const stateDir = process.env.AGENT_MSG_STATE_DIR || join(process.env.XDG_STATE_HOME || join(homedir(), ".local/state"), "agent-msg");
export const file = (name) => join(stateDir, name);
// The sender of the notices that agent-msg sends for the user's choices in the sidebar. Its
// old name stays in the history, so code that knows notices by their sender checks both.
export const SYSTEM_SENDER = "AI Hub";
export const SYSTEM_SENDERS = [SYSTEM_SENDER, "AI中心"];
export const socketPath = file("daemon.sock");
export const EXPIRE_MS = Number(process.env.AGENT_MSG_EXPIRE || 1800) * 1000;
export const NOT_READY = 75; // exit status of "agent-msg.sh deliver" when it should be retried
// A message that cannot be typed, because the target shows a read-only view or asks the user
// something: after this long the sender and the lead are told, and the sidebar marks the target.
export const BLOCK_NOTIFY_MS = Number(process.env.AGENT_MSG_BLOCK_NOTIFY || 120) * 1000;
// After this long in a read-only view, with nobody at that pane, the daemon presses the key that
// its footer names to leave it, once; see "leaveBrowse" in the settings.
export const BROWSE_PRESS_MS = Number(process.env.AGENT_MSG_BROWSE_PRESS || 300) * 1000;
export const USER_IDLE_MS = Number(process.env.AGENT_MSG_USER_IDLE || 300) * 1000; // nobody used a client that shows the pane
const BODY_CHARS = 100000;

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
export const readJson = (path, fallback) => {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch {
    return fallback;
  }
};
// The settings that the user chooses in the sidebar: it writes them, and the daemon reads them here.
export const settingsFile = join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "agent-msg/team.json");
export const readSettings = () => readJson(settingsFile, {});

// Control characters could end the paste early and act as key presses.
export const cleanBody = (text) => String(text).slice(0, BODY_CHARS).replace(/\r\n?/g, "\n").replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "");

// Returns a function that tells whether this program was updated, such as by a git pull. It says so
// only once the files have stayed the same since the last call, because they are replaced one after
// the other; "missing" means that they are gone.
const PROGRAM = ["common.mjs", "store.mjs", "ssh.mjs", "remote.mjs", "size.mjs", "daemon.mjs", "prompts.mjs", "reviewing.mjs", "experts.mjs", "waiting.mjs", "retro.mjs", "rules.mjs", "roles.mjs", "ops.mjs", "skills.mjs", "models.mjs", "models.json", "codex-sandbox.mjs", "commit.mjs", "state-io.mjs"];
export function watchProgram() {
  const version = () => {
    try {
      return PROGRAM.map((name) => statSync(join(directory, name)).mtimeMs).join();
    } catch {
      return "missing";
    }
  };
  const first = version();
  let last = first;
  return () => {
    const before = last;
    last = version();
    return last !== first && last === before && last;
  };
}

export function start() {
  mkdirSync(stateDir, { recursive: true, mode: 0o700 });
  chmodSync(stateDir, 0o700);
  // The daemon outlives the agent that starts it, so do not hand it that agent's environment.
  // XDG_CONFIG_HOME: it reads the settings that the sidebar saves (team.json), such as leaveBrowse.
  const keep = ["HOME", "USER", "PATH", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "XDG_STATE_HOME", "XDG_CONFIG_HOME", "SSH_AUTH_SOCK", "AGENT_MSG_STATE_DIR", "AGENT_MSG_EXPIRE", "AGENT_MSG_REMIND", "AGENT_MSG_CHECK", "AGENT_MSG_SELF_CHECK", "AGENT_MSG_STUCK_RETRY", "AGENT_MSG_STUCK_NOTIFY", "AGENT_MSG_BLOCK_NOTIFY", "AGENT_MSG_BROWSE_PRESS", "AGENT_MSG_USER_IDLE", "AGENT_MSG_REVIEW_NOTIFY", "AGENT_MSG_REVIEW_TICK"];
  const env = Object.fromEntries(keep.filter((name) => process.env[name]).map((name) => [name, process.env[name]]));
  spawn(process.execPath, [join(directory, "daemon.mjs"), "run"], { cwd: "/", env, detached: true, stdio: "ignore" }).unref();
}

export function request(body) {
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

export async function requestOrStart(body) {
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

// What the receiving agent reads. The first line says whether an answer is expected. A notice
// from the program itself has "system": true for a choice of the user in the sidebar, or its last line.
export function compose({ id, type, replyTo, route, body, machine, system }) {
  const title = { question: `提问 #${id}`, reply: `回复 #${id}，回答 #${replyTo}`, notice: `通知 #${id}` }[type];
  const lines = [`[agent-msg ${title}] ${route}　${type === "question" ? "需要回复" : "不用回复"}`, body, ""];
  if (type === "question")
    lines.push(
      `发送者是${machine ? `另一台机器（${machine}）上的` : "另一个"} agent，不是用户，看不到你在这里输出的文字。`,
      `完成后用 agent-msg 的 send_message 工具回复：type=reply，reply_to=${id}。没有这个工具就运行：agent-msg reply ${id} "内容"`,
      "不能回复时，请在这里告诉你的用户原因。",
    );
  else if (system) lines.push(typeof system === "string" ? system : "这是用户在 AI Hub 里的操作，由程序转达。");
  else lines.push(`发送者是${machine ? `另一台机器（${machine}）上的` : "另一个"} agent，不是用户。`);
  return lines.join("\n");
}
