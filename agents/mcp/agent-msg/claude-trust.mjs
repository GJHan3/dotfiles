// Claude asks whether to trust a folder it has not seen, and each project of a repo workspace is
// one. A team in its own repo workspace is trusted ahead in Claude's config file, one key:
// projects["<team workspace>"].hasTrustDialogAccepted, which Claude inherits in the folders below.
// Everything else in the file stays byte for byte: the change is spliced into the text, found by
// a small scanner of the JSON structure. Claude writes the file too, and its lock is not ours:
// the text is read again just before the rename, but a write in those milliseconds is lost.
// See docs/repo-isolation-design.md 11.1.3 and 14.3.
import { chmodSync, copyFileSync, existsSync, lstatSync, readFileSync, realpathSync, renameSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { file } from "./common.mjs";
import { recordedWorkspaces } from "./repo.mjs";

const KEY = "hasTrustDialogAccepted";

// Where Claude keeps it: an older non-empty .config.json in its config folder wins; then
// .claude.json in CLAUDE_CONFIG_DIR, or in the home folder.
function configFile() {
  const dir = process.env.CLAUDE_CONFIG_DIR;
  const legacy = join(dir || join(homedir(), ".claude"), ".config.json");
  if (statSync(legacy, { throwIfNoEntry: false })?.size) return { problem: `Claude 用的是旧的 ${legacy}，不改它` };
  const path = join(dir || homedir(), ".claude.json");
  // A link is followed, so that it stays a link.
  return { path: lstatSync(path, { throwIfNoEntry: false })?.isSymbolicLink() ? realpathSync(path) : path };
}

const workspaces = () => {
  const dir = file("workspaces");
  try {
    return realpathSync(dir);
  } catch {
    return resolve(dir);
  }
};
const real = (path) => {
  try {
    return realpathSync(path);
  } catch {
    return resolve(path);
  }
};
const below = (path, dir) => path.startsWith(`${dir}/`);
// A team workspace that agent-msg made: under the old default folder, or in the list that
// workspacePath keeps. Not anything in the folder the user chose for them: other keys there are not ours.
const ours = (path, listed = recordedWorkspaces()) => below(path, workspaces()) || listed.some((dir) => path === dir || below(path, dir));
const NOT_OURS = "不是 agent-msg 建的团队工作区";

// The scanner: where each member of the object that starts at "start" is.
const SPACE = /[ \t\n\r]/;
function skipSpace(text, at) {
  while (at < text.length && SPACE.test(text[at])) at++;
  return at;
}
function skipString(text, at) {
  if (text[at] !== '"') throw new Error(`expected a string at ${at}`);
  for (at++; at < text.length; at++) {
    if (text[at] === "\\") at++;
    else if (text[at] === '"') return at + 1;
  }
  throw new Error("unterminated string");
}
function skipValue(text, at) {
  const char = text[at];
  if (char === '"') return skipString(text, at);
  if (char === "{" || char === "[") {
    const close = char === "{" ? "}" : "]";
    at = skipSpace(text, at + 1);
    if (text[at] === close) return at + 1;
    for (;;) {
      if (char === "{") {
        at = skipSpace(text, skipString(text, at));
        if (text[at] !== ":") throw new Error(`expected : at ${at}`);
        at = skipSpace(text, at + 1);
      }
      at = skipSpace(text, skipValue(text, at));
      if (text[at] === ",") at = skipSpace(text, at + 1);
      else if (text[at] === close) return at + 1;
      else throw new Error(`expected , or ${close} at ${at}`);
    }
  }
  const match = /^(?:true|false|null|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/.exec(text.slice(at, at + 40));
  if (!match) throw new Error(`unexpected ${char} at ${at}`);
  return at + match[0].length;
}
// { members: [{ key, keyStart, valueStart, valueEnd }], open, close } of the object at "start".
function scanObject(text, start) {
  if (text[start] !== "{") return null;
  const members = [];
  let at = skipSpace(text, start + 1);
  if (text[at] === "}") return { members, open: start, close: at };
  for (;;) {
    const keyStart = at;
    const keyEnd = skipString(text, at);
    at = skipSpace(text, keyEnd);
    at = skipSpace(text, at + 1); // the ":"
    const valueStart = at;
    const valueEnd = skipValue(text, at);
    members.push({ key: JSON.parse(text.slice(keyStart, keyEnd)), keyStart, valueStart, valueEnd });
    at = skipSpace(text, valueEnd);
    if (text[at] === "}") return { members, open: start, close: at };
    at = skipSpace(text, at + 1); // the ","
  }
}
const member = (object, key) => {
  const found = object.members.filter((one) => one.key === key);
  if (found.length > 1) throw new Error(`"${key}" 出现了不止一次`);
  return found[0];
};

// Text spliced in: one more member at the end of an object, in the indentation of its last one.
function addMember(text, object, key, value) {
  const entry = `${JSON.stringify(key)}: ${value}`;
  const last = object.members.at(-1);
  if (!last) return text.slice(0, object.close) + entry + text.slice(object.close);
  const before = object.members.length > 1 ? object.members.at(-2).valueEnd : object.open + 1;
  const gap = text.slice(before, last.keyStart); // the comma before the last member, if any, and its indentation
  const indent = gap.slice(gap.indexOf(",") + 1);
  return text.slice(0, last.valueEnd) + `,${indent}` + entry + text.slice(last.valueEnd);
}
// Text without one member, and the comma that belonged to it.
function removeMember(text, object, one) {
  const index = object.members.indexOf(one);
  if (object.members.length === 1) return text.slice(0, object.open + 1) + text.slice(object.close);
  if (index === 0) return text.slice(0, one.keyStart) + text.slice(object.members[1].keyStart);
  return text.slice(0, object.members[index - 1].valueEnd) + text.slice(one.valueEnd);
}

// The text with the key of root set (true) or taken away (false); null when nothing changes.
function change(text, root, trusted) {
  const top = scanObject(text, skipSpace(text, 0));
  if (!top) throw new Error("不是一个 JSON 对象");
  const projects = member(top, "projects");
  if (!projects) return trusted ? addMember(text, top, "projects", `{${JSON.stringify(root)}: {"${KEY}": true}}`) : null;
  const all = scanObject(text, projects.valueStart);
  if (!all) throw new Error("projects 不是对象");
  const entry = member(all, root);
  if (!entry) return trusted ? addMember(text, all, root, `{"${KEY}": true}`) : null;
  const fields = scanObject(text, entry.valueStart);
  if (!fields) throw new Error(`projects["${root}"] 不是对象`);
  const flag = member(fields, KEY);
  if (trusted) {
    if (!flag) return addMember(text, fields, KEY, "true");
    if (text.slice(flag.valueStart, flag.valueEnd) === "true") return null;
    return text.slice(0, flag.valueStart) + "true" + text.slice(flag.valueEnd);
  }
  if (!flag) return null;
  return fields.members.length === 1 ? removeMember(text, all, entry) : removeMember(text, fields, flag);
}
// What JSON.parse must give for the changed text.
function expected(data, root, trusted) {
  data.projects ??= {};
  if (trusted) data.projects[root] = { ...data.projects[root], [KEY]: true };
  else if (data.projects[root]) {
    const { [KEY]: _gone, ...rest } = data.projects[root];
    if (Object.keys(rest).length) data.projects[root] = rest;
    else delete data.projects[root];
  }
  return data;
}

// Read, change, check, back up, write next to it, read again, rename, read back: once, no retry.
// changes: [[root, trusted]]. Nothing is written when nothing changes.
function edit(changes) {
  const { path, problem } = configFile();
  if (problem) return { ok: false, changed: false, note: problem };
  if (!existsSync(path)) return { ok: false, changed: false, note: `没有 ${path}` };
  let before;
  try {
    before = readFileSync(path, "utf8");
    JSON.parse(before);
  } catch (error) {
    return { ok: false, changed: false, note: `读不了 ${path}：${error.message}` };
  }
  let after = before;
  let want = JSON.parse(before);
  try {
    for (const [root, trusted] of changes) {
      const next = change(after, root, trusted);
      if (next === null) continue;
      after = next;
      want = expected(want, root, trusted);
    }
  } catch (error) {
    return { ok: false, changed: false, note: `看不懂 ${path}：${error.message}` };
  }
  if (after === before) return { ok: true, changed: false, note: "" };
  let parsed;
  try {
    parsed = JSON.parse(after);
  } catch {}
  if (!parsed || JSON.stringify(parsed) !== JSON.stringify(want)) return { ok: false, changed: false, note: "改后的内容校验不通过，没有写" };
  const backup = file("claude-json.bak");
  const temporary = join(dirname(path), `.claude.json.agent-msg-${process.pid}`);
  try {
    writeFileSync(backup, before, { mode: 0o600 });
    chmodSync(backup, 0o600);
    const mode = statSync(path).mode & 0o777;
    writeFileSync(temporary, after, { mode });
    chmodSync(temporary, mode);
    if (readFileSync(path, "utf8") !== before) {
      unlinkSync(temporary);
      return { ok: false, changed: false, note: "Claude 刚改过这个文件，这次没有改" };
    }
    renameSync(temporary, path);
  } catch (error) {
    try {
      unlinkSync(temporary);
    } catch {}
    return { ok: false, changed: false, note: `写不了 ${path}：${error.message}` };
  }
  let now = "";
  try {
    now = readFileSync(path, "utf8");
  } catch {}
  // Equal to ours: it parses, as it was checked before writing; the backup is never needed here.
  if (now === after) return { ok: true, changed: true, note: "" };
  // Someone wrote after us: theirs stays, the backup would undo it. Did ours survive?
  let current;
  try {
    current = JSON.parse(now);
  } catch {}
  const kept = current && changes.every(([root, trusted]) => Boolean(current.projects?.[root]?.[KEY] === true) === trusted);
  return { ok: Boolean(kept), changed: true, note: kept ? "" : "写完后 Claude 又改了这个文件，我们的改动没有留下" };
}

const check = (root) => {
  const path = real(root);
  return ours(path) ? path : "";
};

export function trustClaude(root) {
  const path = check(root);
  if (!path) return { ok: false, changed: false, note: `${root} ${NOT_OURS}` };
  return edit([[path, true]]);
}

export function untrustClaude(root) {
  const path = check(root);
  if (!path) return { ok: false, changed: false, note: `${root} ${NOT_OURS}` };
  return edit([[path, false]]);
}

// Takes away the keys of team workspaces that are gone. Only reads when there are none.
export function sweepClaudeTrust() {
  const { path, problem } = configFile();
  if (problem || !existsSync(path)) return { removed: [], notes: problem ? [problem] : [] };
  let projects;
  try {
    projects = JSON.parse(readFileSync(path, "utf8")).projects ?? {};
  } catch (error) {
    return { removed: [], notes: [`读不了 ${path}：${error.message}`] };
  }
  const listed = recordedWorkspaces();
  const gone = Object.keys(projects).filter((key) => ours(key, listed) && projects[key]?.[KEY] === true && !existsSync(key));
  if (!gone.length) return { removed: [], notes: [] };
  const { ok, note } = edit(gone.map((key) => [key, false]));
  return { removed: ok ? gone : [], notes: note ? [note] : [] };
}
