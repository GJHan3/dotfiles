// Stand-in for an AI agent: an input box with bracketed paste, and a permission dialog.
// Submitting "work" shows the line of a working agent until the next message.
// Submitting "dialog" opens the dialog; "2" closes it; Enter would approve it by mistake.
// A text with STUCK-ONCE ignores the first Enter, and one with STUCK all of them.
// With FAKE_DEAF set, it shows nothing that is typed.
// With FAKE_ASKS set, it asks something a moment after it shows its input box, as Codex does.
let box = "";
let dialog = false;
let pasting = false;
let ignored = false;
process.stdin.setRawMode(true);
process.stdin.setEncoding("utf8");
process.stdout.write("\x1b[?2004h› ");
if (process.env.FAKE_ASKS) setTimeout(() => process.stdout.write("\x1b[2J\x1b[HHooks need review\r\n› 1. Review hooks\r\n  2. Trust all"), 2000);
process.stdin.on("data", (data) => {
  for (const part of data.split(/(\x1b\[20[01]~)/)) {
    if (part === "\x1b[200~") pasting = true;
    else if (part === "\x1b[201~") pasting = false;
    else for (const char of part) key(char);
  }
});
function key(char) {
  if (process.env.FAKE_DEAF) return; // like an agent whose input box is judged wrongly
  if (dialog) {
    if (char !== "\r" && char !== "2") return;
    process.stdout.write(`\r\n${char === "2" ? "DISMISSED" : "APPROVED BY MISTAKE"}\r\n› `);
    dialog = false;
  } else if (char === "\r" && !pasting && (box.includes("STUCK-ONCE") ? !ignored && (ignored = true) : box.includes("STUCK"))) {
    // like an agent that does not take the text now
  } else if (char === "\r" && !pasting) {
    process.stdout.write("\x1b[J");
    dialog = box === "dialog";
    process.stdout.write(dialog ? "\r\nRun this?\r\n› 1. Yes\r\n  2. No\x1b[1A\r\x1b[2C" : `\r\n<<GOT ${box.replace(/[\r\n]+/g, "\r\n")}>>\r\n› `);
    if (box === "work") process.stdout.write("\r\n  esc to interrupt\x1b[1A\r\x1b[2C");
    box = "";
  } else {
    box += char;
    process.stdout.write(char.replace(/[\r\n]/, "\r\n"));
  }
}
