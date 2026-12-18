// The size and the layout of team windows.
// Without a terminal, tmux gives a new window 80x24, so each member gets about 40x10, too small
// for the input box of an agent, and messages stay in it. Such a window gets the size of the
// last terminal instead, made larger where needed so that each member has at least
// MIN_WIDTH x MIN_HEIGHT, and follows the terminals again once one is attached.
// The members of a team window are kept the same size, in a grid that depends only on their
// number, with the AI Hub pane at the right as it is. Once the user drags a border or splits
// a pane there, the window is left as it is.
// A sidebar narrower than SQUEEZED_WIDTH was squeezed by a narrow window: that width is never
// given back to it, as the sidebar widens itself again once there is room (restoreWidth).

import { execFile } from "node:child_process";
import { writeFileSync } from "node:fs";
import { file, readJson } from "./common.mjs";

export const MIN_WIDTH = 60;
export const MIN_HEIGHT = 20;
export const SQUEEZED_WIDTH = 12; // a sidebar narrower than this was squeezed by a narrow window
const DEFAULT_SIZE = { width: 194, height: 43 }; // until a terminal was seen
const FOLLOW_MS = 3000; // how often the daemon looks at the windows
const SIZE_FILE = "window-size.json"; // the size of the window that a terminal showed last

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

// The window size that gives each of "count" members at least the smallest size, also with a
// label line above each pane and the sidebar of the window.
function neededSize(count, sidebarWidth, labels) {
  const cols = columns(count);
  const rows = Math.ceil(count / cols);
  return {
    width: cols * MIN_WIDTH + (cols - 1) + (sidebarWidth ? sidebarWidth + 1 : 0),
    height: rows * MIN_HEIGHT + (rows - 1) + (labels ? 1 : 0), // the line between two rows holds the label of the lower one
  };
}

// Before members are opened in a window whose session has no client: give it the size of the
// last terminal, or larger for "count" members. resize-window also sets the window-size option
// of that window to "manual", which followClients removes again. Only a help: a failure leaves
// the window as it is.
export async function fitTeamWindow(tmux, pane, count) {
  try {
    const [attached, labels] = (await tmux("display-message", "-p", "-t", pane, "#{session_attached}\t#{pane-border-status}")).split("\t");
    if (attached.trim() !== "0") return;
    const sidebar = (await tmux("list-panes", "-t", pane, "-F", "#{@agent_msg_sidebar} #{pane_width}")).split("\n").find((line) => line.startsWith("1 "));
    const last = { ...DEFAULT_SIZE, ...readJson(file(SIZE_FILE), {}) };
    const need = neededSize(count, sidebar ? Number(sidebar.split(" ")[1]) : 0, labels && labels !== "off");
    const width = Math.max(Number(last.width) || DEFAULT_SIZE.width, need.width);
    const height = Math.max(Number(last.height) || DEFAULT_SIZE.height, need.height);
    await tmux("resize-window", "-t", pane, "-x", String(width), "-y", String(height));
    await tmux("set-option", "-w", "-t", pane, "@agent_msg_fixed_size", "1");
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

// Keep the size of the window that a terminal shows, for team windows opened without one.
let lastSize = "";
async function rememberSize(tmux) {
  const windows = await tmux("list-windows", "-a", "-F", "#{session_attached} #{window_active} #{@agent_msg_fixed_size} #{window_width} #{window_height}");
  const shown = windows.split("\n").map((line) => line.split(" ")).find(([attached, active, fixed]) => Number(attached) > 0 && active === "1" && fixed !== "1");
  if (!shown) return;
  const [width, height] = shown.slice(3).map(Number);
  if (`${width}x${height}` === lastSize || !(width > 0 && height > 0)) return;
  lastSize = `${width}x${height}`;
  writeFileSync(file(SIZE_FILE), JSON.stringify({ width, height }));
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
      .then(() => rememberSize(tmux))
      .then(() => arrangeTeams(tmux))
      .catch(() => {});
  }
}
