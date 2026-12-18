import { appendFileSync, existsSync, readFileSync, watchFile } from "node:fs";

// Stand-in for an AI agent: an input box with bracketed paste, and a permission dialog.
// Submitting "work" shows the line of a working agent until the next message.
// Submitting "dialog" opens the dialog; "2" closes it; Enter would approve it by mistake.
// A text with STUCK-ONCE ignores the first Enter, and one with STUCK all of them.
// With FAKE_DEAF set, it shows nothing that is typed.
// With FAKE_ASKS=1, it asks something a moment after it shows its input box, as Codex does.
//
// Confirmation boxes, as the real agents show them (see PROMPTS): FAKE_ASKS=<kind> opens one a
// moment after the start, and submitting "ask-<kind>" opens one while it works.
// - Codex (hooks, trust): a number only moves the cursor (›); Enter confirms the option there.
// - Claude (claude-trust has no numbers: ↑/↓ and Enter; claude-setup has numbers): a number
//   confirms at once.
// Confirming shows "CONFIRMED <number>" and the input box again; Esc closes it with
// "CANCELLED". FAKE_PROMPT_AGAIN=1 opens the same box once more after it was confirmed.
// FAKE_PROMPT_STUCK=1 ignores Enter in a box, and FAKE_KEYLOG=<file> appends every key it gets.
// FAKE_ENTER=once or a file path ignores one Enter or all while the file exists.
// FAKE_TAIL redraws only the end, splitting the last six characters across rows.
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
function inputPrompt() {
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
// Synthetic "browse <view>" commands select the four read-only screens.
// Escape in Ctrl+T goes deeper, and Enter in Browsing rewinds a turn.
let view = "";
let ignoreExit = false;
const views = {
  activity: ["New activity · ↓ Back to bottom · esc\r\n› Ask Codex to do anything\r\n↑ previous · ↓ next · enter collapse · esc back", "\x1b"],
  rewind: ["Browsing · ↵ rewind · esc back", "\x1b"],
  transcript: ["^space select\r\n q close · f3 find · esc browse prompts", "q"],
  claude: ["Showing detailed transcript · ctrl+o to toggle · ?…verbose", "\x0f"],
};
function showView(name) {
  view = name;
  const title = view === "activity" ? "⠏ Working" : "Test";
  const content = view ? "\x1b[?25l" + views[view][0] : "\x1b[?25h" + inputPrompt();
  process.stdout.write("\x1b]2;" + title + "\x07\x1b[2J\x1b[H" + content);
}
function viewKey(char) {
  if (char === views[view][1]) {
    if (ignoreExit) {
      ignoreExit = false;
      return;
    }
    return showView("");
  }
  if (view === "transcript" && char === "\x1b") return showView("rewind");
  if (view === "rewind" && char === "\r") return process.stdout.write("\r\nREWOUND BY MISTAKE");
  process.stdout.write("\r\nUNEXPECTED KEY");
}
let box = "";
let dialog = false;
let pasting = false;
let ignored = false;
let prompt; // { kind, at } while a confirmation box is open
let again = Boolean(process.env.FAKE_PROMPT_AGAIN);

// Texts of real versions: Codex 0.177.4 and Claude Code 2.1.352.
const PROMPTS = {
  hooks: {
    style: "codex",
    title: ["Hooks need review", "4 hooks are new or changed.", "Hooks can run outside the sandbox after you trust them.", ""],
    options: ["Review hooks", "Trust all and continue", "Continue without trusting (hooks won't run)"],
    footer: "enter confirm · esc skip",
  },
  trust: {
    style: "codex",
    title: ["Folder access", process.cwd(), "Trust this folder? Codex can read, edit, and run files here, subject to your permission", "settings. Folder settings can run code automatically, even without a model request. Continue", "only if you trust these files. Your trust decision will be saved.", ""],
    options: ["Trust and continue", "Back to Agent Command Center"],
    footer: "enter continue · esc back · ^c quit",
  },
  // The same, when the folder is in a repository that is not trusted yet (see #293).
  "trust-root": {
    style: "codex",
    title: ["Folder access", process.cwd(), "Trust this folder? Codex can read, edit, and run files here, subject to your permission", "settings. Folder settings can run code automatically, even without a model request. Continue", "only if you trust these files. Your trust decision will be saved.", "Trusting will apply to the repository root.", ""],
    options: ["Trust and continue", "Back to Agent Command Center"],
    footer: "enter continue · esc back · ^c quit",
  },
  "claude-trust": {
    style: "claude",
    numbered: false,
    title: ["Accessing workspace:", process.cwd(), "", "Quick safety check: Is this a project you created or one you trust? (Like your own code, a", "well-known open source project, or work from your team). If not, take a moment to review what's in", "this folder first.", "", "Claude Code'll be able to read, edit, and execute files here.", ""],
    options: ["No, exit", "Yes, I trust this folder"],
    footer: "enter to confirm · esc to cancel",
  },
  "claude-setup": {
    style: "claude",
    title: ["Teach auto mode about your environment?", "Auto mode works better when it knows your environment. Takes about a minute.", ""],
    options: ["Yes", "Not now", "Don't show again"],
    footer: "enter to confirm · esc to cancel",
  },
};

function showPrompt() {
  const { style, title, options, footer, numbered = true } = PROMPTS[prompt.kind];
  const mark = style === "codex" ? "›" : "❯";
  const indent = style === "codex" ? "" : "  ";
  const lines = [...title.map((text) => `  ${text}`), ...options.map((text, i) => `${indent}${i === prompt.at ? mark : " "} ${numbered ? `${i + 1}. ` : ""}${text}`), "", `  ${footer}`];
  process.stdout.write(`\x1b[?25l\x1b[2J\x1b[H${lines.join("\r\n")}`);
}
function openPrompt(kind) {
  if (!PROMPTS[kind]) return false;
  prompt = { kind, at: 0 };
  showPrompt();
  return true;
}
function closePrompt(text) {
  const { kind } = prompt;
  prompt = undefined;
  process.stdout.write(`\x1b[2J\x1b[H\x1b[?25h${text}\r\n› `);
  if (again && text.startsWith("CONFIRMED")) {
    again = false;
    setTimeout(() => openPrompt(kind), 1000);
  }
}
function promptKey(key) {
  const { style, options, numbered = true } = PROMPTS[prompt.kind];
  const number = /^[1-9]$/.test(key) ? Number(key) : 0;
  if (number && numbered && number <= options.length) {
    prompt.at = number - 1;
    if (style === "claude") return closePrompt(`CONFIRMED ${number}`);
    return showPrompt();
  }
  if (key === "\x1b[A" || key === "\x1b[B") {
    prompt.at = (prompt.at + (key === "\x1b[A" ? options.length - 1 : 1)) % options.length;
    return showPrompt();
  }
  if (key === "\r" && process.env.FAKE_PROMPT_STUCK) return;
  if (key === "\r") return closePrompt(`CONFIRMED ${prompt.at + 1}`);
  if (key === "\x1b") return closePrompt("CANCELLED");
}

// Set the screen independently of stdin so even an unexpected Escape is observable.
// The fixture controls the review clock in seconds, including a narrow pane with no time.
if (process.env.FAKE_REVIEW) {
  const file = process.env.FAKE_REVIEW;
  watchFile(file, { interval: 100 }, () => {
    if (!existsSync(file)) return;
    const scene = readFileSync(file, "utf8").trim();
    if (!scene) return;
    const secs = Number(scene);
    const duration = [
      secs >= 3600 && Math.floor(secs / 3600) + "h",
      secs >= 60 && Math.floor((secs % 3600) / 60) + "m",
      String(secs % 60).padStart(secs >= 60 ? 2 : 1, "0") + "s",
    ].filter(Boolean).join(" ");
    const line = scene === "narrow" ? "◦ Reviewing approval request …"
      : scene === "working" ? "• Working (8m 00s • esc to interrupt)"
      : `• Reviewing approval request (${duration} • esc to interrupt)`;
    const command = scene === "working" ? "" : "\r\n  └ /usr/bin/zsh -lc 'touch review-demo.txt'";
    const busy = scene !== "ready";
    process.stdout.write(`\x1b]2;${busy ? "⠇ Test" : "Test"}\x07\x1b[2J\x1b[H` +
      (busy ? line + command + "\r\n\r\n" : "") + inputPrompt());
  });
}

// A model whose name has "missing" (--model or -m) is not there: like a real agent, it prints an
// error and quits, and the pane is back at the shell.
const args = process.argv.slice(2);
const model = args.find((_, at) => ["--model", "-m"].includes(args[at - 1]));
if (model?.includes("missing")) {
  process.stdout.write(`Error: model "${model}" not found\r\n`);
  process.exit(1);
}

process.stdin.setRawMode(true);
process.stdin.setEncoding("utf8");
process.stdout.write("\x1b[?2004h" + inputPrompt());
const asks = process.env.FAKE_ASKS;
if (asks === "1") setTimeout(() => process.stdout.write("\x1b[2J\x1b[HHooks need review\r\n› 1. Review hooks\r\n  2. Trust all"), 2000);
else if (asks) setTimeout(() => openPrompt(asks), 2000);
let pastePrefix = "";
process.stdin.on("data", (data) => {
  if (process.env.FAKE_KEYLOG) appendFileSync(process.env.FAKE_KEYLOG, data);
  // A pty read can end anywhere in a bracketed paste marker. In prompts and
  // read-only views a lone Escape is a key and must take effect immediately.
  data = pastePrefix + data;
  pastePrefix = data.match(/\x1b(?:\[|\[2|\[20|\[20[01])?$/)?.[0] ?? "";
  if (pastePrefix === "\x1b" && (prompt || view)) pastePrefix = "";
  if (pastePrefix) data = data.slice(0, -pastePrefix.length);
  for (const part of data.split(/(\x1b\[20[01]~|\x1b\[[AB])/)) {
    if (part === "\x1b[200~") {
      pasting = true;
      event("paste");
    } else if (part === "\x1b[201~") {
      pasting = false;
      if (FAKE_TAIL) drawTail();
    } else if (prompt && /^\x1b\[[AB]$/.test(part)) promptKey(part);
    else for (const char of part) key(char);
  }
});
function key(char) {
  if (process.env.FAKE_DEAF) return; // like an agent whose input box is judged wrongly
  if (view) return viewKey(char);
  if (prompt) return promptKey(char);
  if (dialog) {
    if (char !== "\r" && char !== "2") return;
    process.stdout.write(`\r\n${char === "2" ? "DISMISSED" : "APPROVED BY MISTAKE"}\r\n› `);
    dialog = false;
  } else if (char === "\r" && !pasting && ignoreEnter()) {
    // like an agent that does not take the text now
  } else if (char === "\r" && !pasting && box.startsWith("ask-") && PROMPTS[box.slice(4)]) {
    const kind = box.slice(4);
    box = "";
    process.stdout.write("\r\n  esc to interrupt"); // it works, then asks
    setTimeout(() => openPrompt(kind), 500);
  } else if (char === "\r" && !pasting) {
    if (box === "browse sticky") {
      ignoreExit = true;
      box = "browse activity";
    }
    if (box.startsWith("browse ") && Object.hasOwn(views, box.slice(7))) {
      showView(box.slice(7));
      box = "";
      return;
    }
    if (box.startsWith("show-bg ")) {
      showBackground(box.slice(8));
      box = "";
      return;
    }
    event("got " + JSON.stringify(box));
    process.stdout.write("\x1b[J");
    dialog = box === "dialog";
    process.stdout.write(dialog ? "\r\nRun this?\r\n› 1. Yes\r\n  2. No\x1b[1A\r\x1b[2C" : `\r\n<<GOT ${box.replace(/[\r\n]+/g, "\r\n")}>>\r\n${inputPrompt()}`);
    if (box === "work") process.stdout.write("\r\n  esc to interrupt\x1b[1A\r\x1b[2C");
    box = "";
  } else {
    if (!box && FAKE_SUGGESTION) process.stdout.write("\x1b[J");
    box += char;
    if (!FAKE_TAIL || !pasting) process.stdout.write(char.replace(/[\r\n]/, "\r\n"));
  }
}
