// The size of team windows while no terminal shows them. tmux then gives a new window 80x24,
// so each member of a team gets about 40x10, too small for the input box of an agent, and
// messages stay in it. Such a window gets a fixed size, and follows the terminals again once
// one is attached to its session.

import { execFile } from "node:child_process";

export const TEAM_WIDTH = 200;
export const TEAM_HEIGHT = 50;
const FOLLOW_MS = 3000; // how often the daemon looks for windows that can follow again

// Runs tmux on the server that a $TMUX value names, as the daemon keeps them.
const tmuxAt = (server) => (...args) =>
  new Promise((resolve, reject) => {
    const env = { ...process.env, TMUX: server };
    delete env.TMUX_PANE;
    execFile("tmux", args, { env, timeout: 10000 }, (error, stdout) => (error ? reject(error) : resolve(stdout.replace(/\n$/, ""))));
  });

// Give the window of a pane a fixed size while its session has no client. resize-window also
// sets the window-size option of that window to "manual", which followClients removes again.
// Only a help: a failure leaves the window as it is.
export async function fitTeamWindow(tmux, pane) {
  try {
    if ((await tmux("display-message", "-p", "-t", pane, "#{session_attached}")).trim() !== "0") return;
    await tmux("resize-window", "-t", pane, "-x", String(TEAM_WIDTH), "-y", String(TEAM_HEIGHT));
    await tmux("set-option", "-w", "-t", pane, "@agent_msg_fixed_size", "1");
  } catch {}
}

// Let fixed windows follow their clients again once their session has one. Unsetting
// window-size resizes only the window that a client shows, so resize-window -A first sizes
// the others to the clients too; it sets "manual" once more, which is unset after it.
export async function followClients(tmux) {
  const windows = await tmux("list-windows", "-a", "-F", "#{window_id} #{session_attached} #{@agent_msg_fixed_size}");
  for (const line of windows.split("\n")) {
    const [window, attached, fixed] = line.split(" ");
    if (fixed !== "1" || !(Number(attached) > 0)) continue;
    await tmux("resize-window", "-A", "-t", window);
    await tmux("set-option", "-wu", "-t", window, "window-size");
    await tmux("set-option", "-wu", "-t", window, "@agent_msg_fixed_size");
  }
}

// For the tick of the daemon: each tmux server it knows, every few seconds. Errors are ignored,
// as a server may have just stopped.
let followed = 0;
export function followServers(servers) {
  if (Date.now() - followed < FOLLOW_MS) return;
  followed = Date.now();
  for (const server of servers) followClients(tmuxAt(server)).catch(() => {});
}
