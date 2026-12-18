// Stand-in for an AI agent: an input box with bracketed paste, and a permission dialog.
// Submitting "work" shows the line of a working agent until the next message.
// Submitting "dialog" opens the dialog; "2" closes it; Enter would approve it by mistake.
// A text with STUCK-ONCE ignores the first Enter, and one with STUCK all of them.
// With FAKE_DEAF set, it shows nothing that is typed.
// With FAKE_ASKS set, it asks something a moment after it shows its input box, as Codex does.
// FAKE_ENTER=once or a file path ignores one Enter or all while the file exists.
// FAKE_TAIL redraws only the end, splitting the last six characters across rows.
import { appendFileSync, existsSync } from "node:fs";
const { FAKE_ENTER, FAKE_TAIL, FAKE_EVENTS, FAKE_SUGGESTION } = process.env;
function event(name) {
  if (FAKE_EVENTS) appendFileSync(FAKE_EVENTS, name + "\n");
}
function ignoreEnter() {
  event("enter");
  if (FAKE_ENTER === "once" || box.includes("STUCK-ONCE")) return !ignored && (ignored = true);
  return FAKE_ENTER ? existsSync(FAKE_ENTER) : box.includes("STUCK");
}
function drawTail() {
  const tail = [...box.replace(/\s/g, "")].slice(-16);
  process.stdout.write("\x1b[2J\x1b[H› " + tail.slice(0, -3).join("") + "\r\n  " + tail.slice(-3).join(""));
}
// An idle Claude shows a dim suggestion after the cursor, outside the typed text.
function prompt() {
  if (!FAKE_SUGGESTION) return "› ";
  const line = "─".repeat(process.stdout.columns);
  return `${line}\r\n❯\u00a0\x1b[2m${FAKE_SUGGESTION}\x1b[0m\r\n${line}\x1b[1A\r\x1b[2C`;
}
// show-bg commands reproduce the status areas of idle and working agents.
function showBackground(mode) {
  const done = "✻ Brewed for 12s · done 上午11:28";
  const shell = "  ⏵⏵ auto mode on · ";
  const terminal = "  1 background terminal running · /ps to view · /stop to close";
  const [above, below = ""] = {
    both: [done + " · 1 shell still running", shell + "1 shell · ↓ to manage"],
    plural: [done + " · 2 shells still running", shell + "2 shells · ↓ to manage"],
    status: [done + " · 2 shells still running", shell + "1 shell · ↓ to ma…"],
    ended: [done + " · 1 shell still running"],
    narrow: [done, shell + "1 shell"],
    folded: ["✻ Brewed for 12s · done\r\n  上午11:28 · 2 shells still\r\n  running"],
    codex: [terminal],
    "codex-short": ["  2 background terminals runni"],
    working: ["• Working (4s • esc to interrupt) ·" + terminal],
    body: [done + " · 1 shell still running\r\n" + shell + "2 shells\r\n" + terminal + "\r\n\r\n" + done],
    finished: [done],
  }[mode];
  const border = "─".repeat(process.stdout.columns);
  const title = mode === "working" ? "⠸ Working" : "Test";
  const prompt = mode.startsWith("codex") || mode === "working" ? "› " : "❯\u00a0";
  process.stdout.write(`\x1b]2;${title}\x07\x1b[2J\x1b[H${above}\r\n\r\n${border}\r\n${prompt}\r\n${border}\r\n${below}\x1b[2A\r\x1b[2C`);
}
let box = "";
let dialog = false;
let pasting = false;
let ignored = false;
process.stdin.setRawMode(true);
process.stdin.setEncoding("utf8");
process.stdout.write("\x1b[?2004h" + prompt());
if (process.env.FAKE_ASKS) setTimeout(() => process.stdout.write("\x1b[2J\x1b[HHooks need review\r\n› 1. Review hooks\r\n  2. Trust all"), 2000);
process.stdin.on("data", (data) => {
  for (const part of data.split(/(\x1b\[20[01]~)/)) {
    if (part === "\x1b[200~") {
      pasting = true;
      event("paste");
    } else if (part === "\x1b[201~") {
      pasting = false;
      if (FAKE_TAIL) drawTail();
    } else for (const char of part) key(char);
  }
});
function key(char) {
  if (process.env.FAKE_DEAF) return; // like an agent whose input box is judged wrongly
  if (dialog) {
    if (char !== "\r" && char !== "2") return;
    process.stdout.write(`\r\n${char === "2" ? "DISMISSED" : "APPROVED BY MISTAKE"}\r\n› `);
    dialog = false;
  } else if (char === "\r" && !pasting && ignoreEnter()) {
    // like an agent that does not take the text now
  } else if (char === "\r" && !pasting) {
    if (box.startsWith("show-bg ")) {
      showBackground(box.slice(8));
      box = "";
      return;
    }
    event("got " + JSON.stringify(box));
    process.stdout.write("\x1b[J");
    dialog = box === "dialog";
    process.stdout.write(dialog ? "\r\nRun this?\r\n› 1. Yes\r\n  2. No\x1b[1A\r\x1b[2C" : `\r\n<<GOT ${box.replace(/[\r\n]+/g, "\r\n")}>>\r\n${prompt()}`);
    if (box === "work") process.stdout.write("\r\n  esc to interrupt\x1b[1A\r\x1b[2C");
    box = "";
  } else {
    if (!box && FAKE_SUGGESTION) process.stdout.write("\x1b[J");
    box += char;
    if (!FAKE_TAIL || !pasting) process.stdout.write(char.replace(/[\r\n]/, "\r\n"));
  }
}
