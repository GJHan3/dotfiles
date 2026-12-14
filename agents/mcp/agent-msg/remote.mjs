// Work with other machines: hand over questions, collect answers, and see the agents there. An
// agent there can only answer a question from here, never start a conversation.
import { randomUUID } from "node:crypto";
import { hostname } from "node:os";
import { cleanBody, compose, EXPIRE_MS } from "./common.mjs";
import { callHost, canConnect, links, problems } from "./ssh.mjs";

const COLLECT_MS = 3000; // how often to ask another machine for answers
const LIST_MS = 1500; // how often to ask another machine for its agents, for the sidebar
const SSH_IDLE_MS = 300000;

export function createRemote({ state, save, record, runScript, finish }) {
  const machine = hostname().split(".")[0].replace(/[^\w-]/g, "") || "ssh";
  const collecting = new Map(); // host -> when answers were last asked for

  // Hand a question to another machine. Repeating this is safe: it recognises the number.
  const deliver = async (job) => {
    if (!canConnect(job.host)) return;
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
  const tick = () => {
    const hosts = new Set(state.questions.filter((question) => question.host && question.delivered && !question.received).map(({ host }) => host));
    for (const host of hosts) if (canConnect(host) && Date.now() - (collecting.get(host) ?? 0) > COLLECT_MS) collect(host);
    for (const [host, connection] of links) if (!hosts.has(host) && !connection.calls.size && Date.now() - connection.used > SSH_IDLE_MS) connection.close();
  };
  // Another machine types this question into an agent here that runs without tmux.
  const register = ({ peer, machine, id, from, place, kind, body }) => {
    if (!/^\d+:%\d+$/.test(place)) return { status: "failed", detail: "bad pane" };
    let question = state.questions.find((other) => other.remote?.peer === peer && other.remote.id === id);
    if (!question) {
      question = { id: state.next++, created: Date.now(), delivered: Date.now(), sender: `remote:${peer}`, target: `ssh:${place}`, from: `${machine}/${from}`, to: `ssh:${kind}`, tmux: "ssh", remote: { peer, id, machine } };
      state.questions.push(question);
      save();
      record({ ...question, type: "question", body: cleanBody(body) }, "delivered", "");
    }
    return { question: question.id };
  };
  const takeAnswers = ({ peer, done }) => {
    state.outbox = state.outbox.filter((item) => item.peer !== peer || !done?.includes(item.key));
    if (done?.length) save();
    return { items: state.outbox.filter((item) => item.peer === peer) };
  };
  return { deliver, tick, askAgents, agentsOn, forget, prepareVisitor, register, takeAnswers };
}
