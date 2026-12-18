// What waits for a pane that is gone: questions that no one will answer, and messages that no one
// will read. The daemon checks it every AGENT_MSG_CHECK seconds, see daemon.mjs.

// A pane that is there but runs no agent may be one whose agent is still starting, as just after
// a team was opened: what waits for it is kept that long.
export const STARTING_MS = 5 * 60 * 1000;

// Whether a question or a waiting message of this tmux server is for nothing: its target runs no
// agent any more, or its sender was a pane (not the user outside tmux) that is gone. A message
// being typed right now stays, and so does what goes over SSH or to another machine.
export function isGone(entry, tmux, agentPanes, allPanes, now = Date.now()) {
  if (entry.tmux !== tmux || entry.host || entry.remote || entry.delivering) return false;
  if (entry.target && !allPanes.has(entry.target)) return true;
  if (entry.target && !agentPanes.has(entry.target) && now - (entry.created ?? 0) > STARTING_MS) return true;
  return Boolean(entry.sender?.startsWith("%") && !allPanes.has(entry.sender));
}

// Removes them from state; true if it removed anything.
export function dropGone(state, tmux, agentPanes, allPanes, now = Date.now()) {
  [agentPanes, allPanes] = [new Set(agentPanes), new Set(allPanes)];
  const gone = (entry) => isGone(entry, tmux, agentPanes, allPanes, now);
  const before = state.jobs.length + state.questions.length;
  state.jobs = state.jobs.filter((job) => !gone(job));
  state.questions = state.questions.filter((question) => !gone(question));
  return state.jobs.length + state.questions.length !== before;
}
