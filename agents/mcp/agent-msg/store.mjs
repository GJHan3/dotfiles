// What the daemon keeps on disk: waiting messages, open questions, answers for other machines,
// proposals for a team, and the history. It also runs agent-msg.sh for a message.
import { execFile } from "node:child_process";
import { appendFileSync, readFileSync, renameSync, statSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { file, readJson, script } from "./common.mjs";

const HISTORY_BYTES = 1024 * 1024;
// A question that waits for its answer: delivered, and neither answered nor answered under a newer
// number.
export const isOpen = (question) => Boolean(question.delivered && !question.answered && !question.superseded);

export function createStore() {
  const state = { next: 1, jobs: [], servers: [], questions: [], outbox: [], proposals: [], ...readJson(file("queue.json"), {}) };
  state.peer ??= randomUUID(); // how other machines recognise this one
  const waiting = new Map(); // job id -> function that answers the sender

  const save = () => {
    writeFileSync(file("queue.json.tmp"), JSON.stringify(state));
    renameSync(file("queue.json.tmp"), file("queue.json"));
  };
  // A line at the end of a log; a log that grew too large loses its older half.
  const append = (name, entry) => {
    const path = file(name);
    appendFileSync(path, `${JSON.stringify(entry)}\n`);
    if (statSync(path).size > HISTORY_BYTES) {
      const lines = readFileSync(path, "utf8").split("\n");
      writeFileSync(`${path}.tmp`, lines.slice(Math.floor(lines.length / 2)).join("\n"));
      renameSync(`${path}.tmp`, path);
    }
  };
  const record = (job, status, detail) => {
    const { id, type, replyTo, from, to, body } = job;
    append("history.jsonl", { time: new Date().toISOString(), id, type, replyTo, from, to, status, detail, body });
  };
  // What happened to a team besides its messages, for its retrospective (retro.mjs): kind is
  // stuck, unstuck, prompt, prompt_gone, answered, reminded, round_start or round_end. Returns
  // its number, such as "E17", which the lead cites.
  const event = ({ team = "", kind, pane = "", ref = "", value = "" }) => {
    state.nextEvent = (state.nextEvent ?? 0) + 1;
    const id = `E${state.nextEvent}`;
    save();
    append("events.jsonl", { time: new Date().toISOString(), id, team, kind, pane, ref, value });
    return id;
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
  // An answer under a newer number also answers older questions between the same two panes: they
  // are no longer shown or reminded of, and are not chosen for a reply; one to their number still
  // arrives.
  const supersede = (question, reply) => {
    for (const other of state.questions)
      if (other !== question && isOpen(other) && other.tmux === question.tmux && other.sender === question.sender && other.target === question.target && other.created < reply.created) other.superseded = Date.now();
  };
  const finish = (job, status, detail) => {
    if (!state.jobs.includes(job)) return; // the user turned off that machine meanwhile
    state.jobs = state.jobs.filter((other) => other !== job);
    const question = state.questions.find(({ id }) => id === (job.type === "reply" ? job.replyTo : job.id));
    if (question && status === "delivered") question[job.type === "reply" ? "answered" : "delivered"] = Date.now();
    else if (question && job.type === "question") state.questions = state.questions.filter((other) => other !== question);
    if (question && status === "delivered" && job.type === "reply") supersede(question, job);
    save();
    const at = Date.now(); // a round starts no later than the record of its task
    record(job, status, detail);
    if (job.stuck) event({ team: job.stuck.team, kind: "unstuck", pane: job.target, ref: `#${job.id}`, value: Date.now() - job.stuck.since });
    // A task from the leader of a team starts a round of it, and the answer of its lead ends it.
    if (status === "delivered" && job.type === "reply") store.rounds?.ended(job);
    // A task that reached a team lead from its leader makes the plan of that team out of date, see
    // "task-arrived" in agent-msg.sh. Only once the lead has it, not when it was sent.
    if (status === "delivered" && job.type === "question" && !job.host && !job.remote && !job.via)
      runScript(job, ["task-arrived", job.sender, job.target, String(job.id)]).then(({ text }) => {
        const team = text.match(/^round (\S+)$/m)?.[1];
        if (team) store.rounds?.started(job, team, at);
      });
    const answer = waiting.get(job.id);
    waiting.delete(job.id);
    if (answer) answer({ status, detail });
    else if (status !== "delivered" && job.remote) state.outbox.push({ key: randomUUID(), time: Date.now(), ...job.remote, failed: detail });
    else if (status !== "delivered") runScript(job, ["notice", `message ${job.id} ${job.from} → ${job.to} ${status}: ${detail}`]);
  };
  const useServer = (tmux) => {
    if (!state.servers.includes(tmux)) state.servers.push(tmux);
  };
  // "rounds" is set by the daemon, see createRounds in retro.mjs.
  const store = { state, waiting, save, record, event, runScript, finish, useServer, rounds: null };
  return store;
}
