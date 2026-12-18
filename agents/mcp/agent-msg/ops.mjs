// Commands that members of teams run again and again, which a lead may turn into a skill
// (skills.mjs), see docs/retro-design.md §11a. At the end of each round the daemon reads the
// conversations of the Claude members of the team (those of Codex cannot be read reliably yet),
// drops every command that looks like it holds a credential, and keeps only a signature of the
// others: paths, numbers, hashes, addresses, hosts and quoted strings replaced by placeholders.
// The commands themselves are never written anywhere.
import { readdirSync, readFileSync, renameSync, writeFileSync, existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { file, readJson } from "./common.mjs";

// --- credentials ---

// Text that looks like a credential. Where one is needed, a skill names an SSH alias or an
// environment variable ($NAME), which these allow.
const CREDENTIALS = [
  [/\b(password|passwd|token|secret|api[_-]?key)\b\s*[=:]\s*["']?(?!\$)[^\s"'$]+/i, "a secret after password/token/secret/api key"],
  [/\bsshpass\s+-p/, "sshpass -p"],
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----/, "a private key"],
  [/:\/\/[^/\s:@]+:[^/\s@]+@/, "user:password@ in an address"],
  [/\b(Authorization:|Bearer)\s+(?!\$)\S+/i, "an Authorization or Bearer value"],
  [/(?<![\w/+.-])[0-9a-fA-F]{32,}(?![\w/+=.-])/, "a long hexadecimal string"],
  // Base64 mixes upper and lower case; a long path does not start like it.
  [/(?<![\w/+.-])(?!\/)(?=[A-Za-z0-9+/]*[A-Z])(?=[A-Za-z0-9+/]*[a-z])[A-Za-z0-9+/]{32,}={0,2}(?![\w/+=.-])/, "a long base64 string"],
  [/\bAKIA[0-9A-Z]{16}\b/, "an AWS key"],
  [/\bghp_[A-Za-z0-9]{20,}/, "a GitHub token"],
  [/\bsk-[A-Za-z0-9_-]{16,}/, "an API key (sk-)"],
];
// What in "text" looks like a credential: a list of descriptions, empty when nothing does.
export const credentials = (text) => [...new Set(CREDENTIALS.filter(([pattern]) => pattern.test(String(text ?? ""))).map(([, what]) => what))];

// --- signatures ---

const OPTIONS_WITH_VALUE = new Set(["-p", "-i", "-o", "-l", "-F", "-J", "-L", "-R", "-D", "-W", "-b", "-c", "-E", "-m", "-O", "-Q", "-S", "-w"]);
function word(token) {
  if (/^\w+:\/\//.test(token)) return "<url>";
  if (/^[\w.-]+@[\w.-]+(:\S*)?$/.test(token)) return "<host>";
  if (token.includes("/") || token.startsWith("~")) return "<path>";
  if (/^[0-9a-f]{7,}$/i.test(token)) return "<sha>";
  return token.replace(/\b\d+\b/g, "<n>").replace(/^(-[A-Za-z])\d+$/, "$1<n>");
}
function segment(text) {
  const tokens = text
    .replace(/'[^']*'|"(?:[^"\\]|\\.)*"/g, "<str>")
    .trim()
    .split(/\s+/)
    .filter(Boolean);
  const out = tokens.map(word);
  // The machine of ssh: its first word that is not an option.
  if (tokens[0] === "ssh" || tokens[0] === "scp" || tokens[0] === "rsync") {
    for (let i = 1; i < tokens.length; i++) {
      if (tokens[i].startsWith("-")) {
        if (OPTIONS_WITH_VALUE.has(tokens[i])) i++;
        continue;
      }
      if (tokens[0] === "ssh") out[i] = "<host>";
      break;
    }
  }
  return out.join(" ");
}
// The signature of a command: the same for runs that differ only in their arguments.
export function signature(command) {
  // A quoted string is one placeholder, unless it holds commands itself, as for ssh: then those
  // are kept without the quotes, so that both kinds of quotes give the same signature.
  const parts = String(command ?? "")
    .replace(/\\\n/g, " ")
    .replace(/\n+/g, " ; ")
    .replace(/'([^']*)'|"((?:[^"\\]|\\.)*)"/g, (all, single, double) => (/&&|\|\||;|\|/.test(single ?? double) ? ` ${single ?? double} ` : "<str>"))
    .split(/(&&|\|\||;|\|)/);
  return parts
    .map((part) => (/^(&&|\|\||;|\|)$/.test(part) ? part : segment(part)))
    .filter((part, index, all) => part && !(/^(;|&&)$/.test(part) && (index === all.length - 1 || /^(;|&&)$/.test(all[index + 1] ?? ""))))
    .join(" ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 240);
}
// Commands that every agent runs all the time: no skill would help with them.
const COMMON = /^(cd|ls|cat|pwd|echo|sleep|head|tail|wc|grep|rg|find|sed -n|git (status|diff|log|show|add|commit)|node --check|bash -n)\b/;
const trivial = (sig) =>
  sig
    .split(/ (?:&&|\|\||;|\|) /)
    .every((part) => COMMON.test(part) || part.split(" ").length < 2);

// --- the conversations of members ---

const claudeProjects = () => join(homedir(), ".claude/projects");
function conversationFile(id) {
  if (!/^[\w-]+$/.test(id ?? "")) return "";
  let projects = [];
  try {
    projects = readdirSync(claudeProjects());
  } catch {}
  return projects.map((project) => join(claudeProjects(), project, `${id}.jsonl`)).find(existsSync) ?? "";
}

// What a Claude member did between "start" and "end": { sigs: Map(sig -> { count, errors }),
// skills: Map(name -> count), redacted }.
export function readConversation(path, start, end) {
  const sigs = new Map();
  const skills = new Map();
  let redacted = 0;
  const pending = new Map(); // tool use id -> its signature, for its result
  let text = "";
  try {
    text = readFileSync(path, "utf8");
  } catch {}
  for (const line of text.split("\n")) {
    if (!line.includes('"tool_')) continue;
    let entry;
    try {
      entry = JSON.parse(line);
    } catch {
      continue;
    }
    const at = Date.parse(entry.timestamp);
    if (!(at >= start && at <= end) || !Array.isArray(entry.message?.content)) continue;
    for (const item of entry.message.content) {
      if (item.type === "tool_use" && item.name === "Bash" && typeof item.input?.command === "string") {
        if (credentials(item.input.command).length) {
          redacted++;
          continue;
        }
        const sig = signature(item.input.command);
        if (!sig || trivial(sig)) continue;
        const known = sigs.get(sig) ?? { count: 0, errors: 0 };
        known.count++;
        sigs.set(sig, known);
        pending.set(item.id, sig);
      } else if (item.type === "tool_use" && item.name === "Skill") {
        const name = String(item.input?.skill ?? item.input?.name ?? "").replace(/^.*:/, "");
        if (name) skills.set(name, (skills.get(name) ?? 0) + 1);
      } else if (item.type === "tool_result" && item.is_error && pending.has(item.tool_use_id)) {
        sigs.get(pending.get(item.tool_use_id)).errors++;
      }
    }
  }
  return { sigs, skills, redacted };
}

// The members of a team as the archive knows them (teams.json, saved every minute).
export const membersOf = (team) => readJson(file("teams.json"), []).find(({ id }) => id === team)?.members ?? [];

// --- what is saved ---

const loadOps = () => ({ sigs: {}, proposed: {}, ...readJson(file("ops.json"), {}) });
function saveOps(data) {
  writeFileSync(file("ops.json.tmp"), JSON.stringify(data), { mode: 0o600 });
  renameSync(file("ops.json.tmp"), file("ops.json"));
}

// For the daemon at the end of a round: what its Claude members ran, as { repeats, used,
// redacted }, also added to ops.json. repeats: [{ sig, count, errors, members }]; used: skill
// name -> how often it was called.
export function extractRound(round) {
  const bySig = new Map();
  const used = {};
  let redacted = 0;
  for (const member of membersOf(round.team).filter(({ type }) => type === "claude")) {
    const path = conversationFile(member.conversation);
    if (!path) continue;
    const found = readConversation(path, round.start, round.end);
    redacted += found.redacted;
    for (const [name, count] of found.skills) used[name] = (used[name] ?? 0) + count;
    for (const [sig, { count, errors }] of found.sigs) {
      const known = bySig.get(sig) ?? { sig, count: 0, errors: 0, members: [] };
      known.count += count;
      known.errors += errors;
      known.members.push(member.name);
      bySig.set(sig, known);
    }
  }
  const repeats = [...bySig.values()].sort((a, b) => b.count - a.count).slice(0, 50);
  if (repeats.length) {
    const data = loadOps();
    for (const { sig, count, members } of repeats) {
      data.sigs[sig] ??= { rounds: {} };
      data.sigs[sig].rounds[round.round] = { count, members, end: round.end };
    }
    saveOps(data);
  }
  return { repeats, used, redacted };
}

// Signatures that may become a skill: run at least 3 times in at least 2 rounds, or by at least
// 2 members in one round. With "proposed", also those that a skill was proposed for already.
export function candidates({ proposed = false } = {}) {
  const data = loadOps();
  return Object.entries(data.sigs)
    .filter(([sig]) => proposed || !data.proposed[sig])
    .flatMap(([sig, { rounds }]) => {
      const list = Object.entries(rounds);
      const count = list.reduce((sum, [, { count: each }]) => sum + each, 0);
      const shared = list.some(([, { members }]) => members.length >= 2);
      return (list.length >= 2 && count >= 3) || shared ? [{ sig, count, rounds: list.map(([round]) => round), members: [...new Set(list.flatMap(([, { members }]) => members))] }] : [];
    });
}
export function markProposed(sigs, id) {
  const data = loadOps();
  for (const sig of sigs) data.proposed[sig] = id;
  saveOps(data);
}

// The lines of the facts about repeated commands, for the notice at the end of a round.
export function repeatLines(round) {
  const here = new Set((round.facts?.repeats ?? []).map(({ sig }) => sig));
  const list = candidates().filter(({ sig }) => here.has(sig));
  const lines = list.slice(0, 8).map(({ sig, count, rounds, members }) => `- \`${sig}\`（${count} 次，${rounds.length} 轮，${members.join("、")}）`);
  const hidden = round.facts?.redacted?.value ? [`（另有 ${round.facts.redacted.value} 条命令像含有凭证，已丢弃，不统计）`] : [];
  return lines.length ? ["重复操作（可以用 propose_skill 沉淀成技能的候选，只列签名）：", ...lines, ...hidden] : hidden;
}
