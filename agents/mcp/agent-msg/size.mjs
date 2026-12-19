// The layout of team windows.
// A team window has the size that tmux gives it: with window-size "latest", that of the terminal
// in use, so that it follows the computer the user works on, also when two are attached to the
// session with screens of different sizes. agent-msg never fixes its size, so that it never
// gets larger than the screen; when the size changes, the members are arranged again: by the
// window-resized hook of tmux.conf, which runs "size.mjs arrange", and by the daemon.
// The members of a team window are kept the same size, in a grid that depends only on their
// number, with the AI Hub pane at the right as it is. Once the user drags a border or splits
// a pane there, the window is left as it is.
// A sidebar narrower than SQUEEZED_WIDTH was squeezed by a narrow window: that width is never
// given back to it, as the sidebar widens itself again once there is room (restoreWidth).
// A session with no terminal attached gives new windows its default-size, 80x24 unless set: too
// small for the input boxes of agents, and messages stay in them. So before a team window is
// opened or grows there, the session gets a default-size: that of the terminal used last, or
// larger for the members (see sessionSize). It is no fixed size: once a terminal is attached,
// window-size "latest" takes over.
// Older versions fixed the size of team windows (window-size "manual", @agent_msg_fixed_size)
// and kept the last size in window-size.json: followClients undoes the first, the second is no
// longer read.

import { execFile } from "node:child_process";
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { file, readJson } from "./common.mjs";

export const SQUEEZED_WIDTH = 12; // a sidebar narrower than this was squeezed by a narrow window
export const MIN_WIDTH = 60; // each member at least, in a session without a terminal
export const MIN_HEIGHT = 20;
const NO_CLIENT_SIZE = { width: 200, height: 50 }; // when no terminal is attached anywhere
const SIDEBAR_WIDTH = 36; // as in agent-msg.sh, for the AI Hub pane that may open beside them
const FOLLOW_MS = 3000; // how often the daemon looks at the windows

// Runs tmux on the server that a $TMUX value names, as the daemon keeps them.
const tmuxAt = (server) => (...args) =>
  new Promise((resolve, reject) => {
    const env = { ...process.env, TMUX: server };
    delete env.TMUX_PANE;
    execFile("tmux", args, { env, timeout: 10000 }, (error, stdout) => (error ? reject(error) : resolve(stdout.replace(/\n$/, ""))));
  });

// Columns of the grid for a number of members: one row up to three, 2x2 for four, and for more
// about as many columns as rows, with each row full.
export function columns(count) {
  if (count <= 3) return Math.max(count, 1);
  if (count === 4) return 2;
  const root = Math.sqrt(count);
  if (count % Math.ceil(root) === 0) return Math.ceil(root);
  let best = count; // a prime: one row
  for (let divisor = 2; divisor < count; divisor++) if (count % divisor === 0 && Math.abs(divisor - root) < Math.abs(best - root)) best = divisor;
  return best;
}

// Sizes of the parts of a length, with a line between two parts.
const split = (length, parts) => {
  const base = Math.floor((length - (parts - 1)) / parts);
  const extra = length - (parts - 1) - base * parts;
  return Array.from({ length: parts }, (_, index) => base + (index < extra ? 1 : 0));
};

// tmux checks a layout by this sum.
const checksum = (layout) => {
  let sum = 0;
  for (const char of Buffer.from(layout)) sum = (((sum >> 1) + ((sum & 1) << 15)) + char) & 0xffff;
  return sum.toString(16).padStart(4, "0");
};

// A layout for select-layout: the members in a grid of equal cells, and the sidebar, if any,
// at the right over the whole height with its width.
export function teamLayout(width, height, members, sidebar) {
  const cell = (w, h, x, y, pane) => `${w}x${h},${x},${y},${pane.slice(1)}`;
  const area = sidebar ? width - sidebar.width - 1 : width;
  const cols = columns(members.length);
  const rows = Math.ceil(members.length / cols);
  const widths = split(area, cols);
  const heights = split(height, rows);
  const row = (index, y) => {
    let x = 0;
    return widths.map((w, col) => {
      const text = cell(w, heights[index], x, y, members[index * cols + col]);
      x += w + 1;
      return text;
    });
  };
  // The cells side by side in the window: the members of one row, or the column of rows.
  let parts;
  if (rows === 1) parts = row(0, 0);
  else {
    let y = 0;
    const lines = heights.map((h, index) => {
      const cells = row(index, y);
      const text = cells.length > 1 ? `${area}x${h},0,${y}{${cells.join(",")}}` : cells[0];
      y += h + 1;
      return text;
    });
    parts = [`${area}x${height},0,0[${lines.join(",")}]`];
  }
  if (sidebar) parts.push(cell(sidebar.width, height, area + 1, 0, sidebar.pane));
  const body = parts.length > 1 ? `${width}x${height},0,0{${parts.join(",")}}` : parts[0];
  return `${checksum(body)},${body}`;
}

// Before members are opened in the session of "target", or beside it: when no terminal is
// attached to that session, set its default-size to the larger of the size of the terminal that
// was used last on this server (200x50 without one) and what "count" members need at least.
// default-size is not enough: tmux uses it only for new windows, and with window-size "latest"
// a new window takes the size of the terminal used last on the server, also when that one shows
// another session. So with "grow", the window of "target", a team window, is made that large
// where it is smaller, and window-size is unset at once, so that it is not left "manual" and
// follows a terminal once one is attached to its session.
// Only a help: a failure leaves the session as it is.
export async function sessionSize(tmux, target, count, { grow = false } = {}) {
  try {
    const [attached, session, labels, sidebarOn, windowWidth, windowHeight] = (await tmux("display-message", "-p", "-t", target, "#{session_attached}\t#{session_id}\t#{pane-border-status}\t#{@agent_msg_sidebar_on}\t#{window_width}\t#{window_height}")).split("\t");
    if (attached.trim() !== "0") return;
    const clients = (await tmux("list-clients", "-F", "#{client_activity} #{client_width} #{client_height}")).split("\n").filter(Boolean).map((line) => line.split(" ").map(Number));
    const [, lastWidth, lastHeight] = clients.sort((a, b) => b[0] - a[0])[0] ?? [0, NO_CLIENT_SIZE.width, NO_CLIENT_SIZE.height];
    const cols = columns(count);
    const rows = Math.ceil(count / cols);
    const width = Math.max(lastWidth, cols * MIN_WIDTH + (cols - 1) + (sidebarOn ? SIDEBAR_WIDTH + 1 : 0));
    const height = Math.max(lastHeight, rows * MIN_HEIGHT + (rows - 1) + (labels && labels !== "off" ? 1 : 0)); // the line between two rows holds the label of the lower one
    await tmux("set-option", "-t", session, "default-size", `${width}x${height}`);
    if (grow && (Number(windowWidth) < width || Number(windowHeight) < height)) {
      await tmux("resize-window", "-t", target, "-x", String(Math.max(width, Number(windowWidth))), "-y", String(Math.max(height, Number(windowHeight))));
      await tmux("set-option", "-wu", "-t", target, "window-size");
    }
  } catch {}
}

// Arrange the members of a team window in their grid, see the top of this file. "force" when
// members were added, also after the user changed the window. Remembers what it arranged, so
// that a later call can tell a change by the user from a new size or other panes.
export async function arrangeTeam(tmux, window, { force = false } = {}) {
  const [size, zoomed, arranged, byUser] = (await tmux("display-message", "-p", "-t", window, "#{window_width}x#{window_height}\t#{window_zoomed_flag}\t#{@agent_msg_arranged}\t#{@agent_msg_user_layout}")).split("\t");
  if (zoomed === "1") return;
  // Where the panes are. Not window_layout, which changes with the active pane too.
  const layout = async () => (await tmux("list-panes", "-t", window, "-F", "#{pane_left},#{pane_top},#{pane_width}x#{pane_height}")).split("\n").join(";");
  const panes = (await tmux("list-panes", "-t", window, "-F", "#{pane_id}\t#{@team_name}\t#{@agent_msg_sidebar}\t#{pane_width}")).split("\n").map((line) => {
    const [pane, team, sidebar, width] = line.split("\t");
    return { pane, team, sidebar: sidebar === "1", width: Number(width) };
  });
  const setOption = (...args) => tmux("set-option", "-w", "-t", window, ...args);
  const markUser = () => setOption("@agent_msg_user_layout", "1");
  // A pane that the user opened there.
  if (panes.some(({ team, sidebar }) => !team && !sidebar)) return byUser === "1" ? undefined : markUser();
  const members = panes.filter(({ team }) => team).map(({ pane }) => pane);
  if (!members.length) return;
  // @agent_msg_arranged: "<situation> sidebar=<width of the AI Hub pane, or -> <layout>". The width
  // of the sidebar is kept apart because it changes without the user touching the members: the
  // sidebar sets it back to its width after a narrow window, and the members beside it change too.
  // So a new width of the sidebar arranges the members again, and only another layout with the
  // same width counts as the user's. A value without "sidebar=" is from an older version.
  const situation = `${size} ${panes.map(({ pane }) => pane).join(",")}`;
  const [width, height] = size.split("x").map(Number);
  let sidebar = panes.find((pane) => pane.sidebar);
  // When the window was resized, tmux took or gave the sidebar part of the difference: it gets
  // its width from before again, where the members still have room beside it. Not a width it
  // had while squeezed by a narrow window: the sidebar widened itself since, and would be made
  // narrow again for good, as it only widens itself once.
  const before = Number(/ sidebar=(\d+) /.exec(arranged)?.[1]);
  const cols = columns(members.length);
  if (sidebar && before >= SQUEEZED_WIDTH && before !== sidebar.width && !arranged.startsWith(`${size} `) && width - before - 1 >= cols * 3)
    sidebar = { ...sidebar, width: before };
  const sidebarWidth = sidebar ? String(sidebar.width) : "-";
  if (!force) {
    if (byUser === "1") return;
    if (arranged.startsWith(`${situation} `)) {
      const now = await layout();
      const [, recorded, last] = /^sidebar=(\S+) (.*)$/.exec(arranged.slice(situation.length + 1)) ?? [null, sidebarWidth, arranged.slice(situation.length + 1)];
      if (last === now) return;
      if (recorded === sidebarWidth) return markUser();
    }
  }
  await tmux("select-layout", "-t", window, teamLayout(width, height, members, sidebar));
  await setOption("@agent_msg_arranged", `${situation} sidebar=${sidebarWidth} ${await layout()}`);
  await tmux("set-option", "-wu", "-t", window, "@agent_msg_user_layout");
}

// Windows that an older version fixed follow their clients again once their session has one.
// Unsetting window-size resizes only the window that a client shows, so resize-window -A first
// sizes the others to the clients too; it sets "manual" once more, which is unset after it.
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

// Team windows opened by an older version have no @agent_msg_team_window, so neither the
// window-resized hook nor arrangeTeams arranges them: a window with a member of a team that the
// archive (teams.json) knows gets the mark. Its panes stay as they are: what is there now is
// recorded as arranged (see @agent_msg_arranged in arrangeTeam), so the next new size arranges it.
async function markTeamWindows(tmux) {
  const known = readJson(file("teams.json"), []);
  const ids = new Set(known.map(({ id }) => id));
  const names = new Set(known.map(({ team }) => team));
  const panes = await tmux("list-panes", "-a", "-F", "#{window_id}\t#{@agent_msg_team_window}\t#{@team_name}\t#{@team_id}");
  const windows = new Set();
  for (const line of panes.split("\n")) {
    const [window, marked, team, id] = line.split("\t");
    if (marked !== "1" && team && (ids.has(id) || names.has(team))) windows.add(window);
  }
  for (const window of windows) {
    const size = await tmux("display-message", "-p", "-t", window, "#{window_width}x#{window_height}");
    const list = (await tmux("list-panes", "-t", window, "-F", "#{pane_id}\t#{@agent_msg_sidebar}\t#{pane_width}\t#{pane_left},#{pane_top},#{pane_width}x#{pane_height}")).split("\n").map((line) => line.split("\t"));
    const sidebar = list.find(([, flag]) => flag === "1");
    const situation = `${size} ${list.map(([pane]) => pane).join(",")}`;
    await tmux("set-option", "-w", "-t", window, "@agent_msg_arranged", `${situation} sidebar=${sidebar ? sidebar[2] : "-"} ${list.map((item) => item[3]).join(";")}`);
    await tmux("set-option", "-w", "-t", window, "@agent_msg_team_window", "1");
  }
}

// Arrange the team windows again where their size or panes changed.
async function arrangeTeams(tmux) {
  const windows = await tmux("list-windows", "-a", "-F", "#{window_id} #{@agent_msg_team_window}");
  for (const line of windows.split("\n")) {
    const [window, team] = line.split(" ");
    if (team === "1") await arrangeTeam(tmux, window).catch(() => {});
  }
}

// For the tick of the daemon: each tmux server it knows, every few seconds. Errors are ignored,
// as a server may have just stopped.
let followed = 0;
export function followServers(servers) {
  if (Date.now() - followed < FOLLOW_MS) return;
  followed = Date.now();
  for (const server of servers) {
    const tmux = tmuxAt(server);
    followClients(tmux)
      .then(() => markTeamWindows(tmux))
      .then(() => arrangeTeams(tmux))
      .catch(() => {});
  }
}

// From the window-resized hook of tmux.conf: "size.mjs arrange <$TMUX value> <window>". Only
// team windows; any error is ignored, the daemon arranges them again in a few seconds.
const run = () => {
  try {
    return realpathSync(process.argv[1]) === fileURLToPath(import.meta.url); // not when imported
  } catch {
    return false;
  }
};
if (process.argv[2] === "arrange" && run()) {
  const [server, window] = process.argv.slice(3);
  const tmux = tmuxAt(server);
  tmux("display-message", "-p", "-t", window, "#{@agent_msg_team_window}")
    .then((team) => team === "1" && arrangeTeam(tmux, window))
    .catch(() => {});
}
