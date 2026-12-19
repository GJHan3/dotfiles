// Experts: members whose instructions, skills, MCP servers and model are set up before. Each is a
// folder, in this repository (agents/experts) or only on this machine (~/.config/agent-msg/experts);
// one on this machine wins when both have the same name:
//   expert.json      { "type": "claude", "description", "role", "model", "effort", "access" }
//   instructions.md  how it works, added to its system prompt
//   skills/          skills only it uses
//   mcp.json         MCP servers only it uses, as { "mcpServers": { ... } }; write secrets as ${NAME}
//                    and keep them in the environment, never in the file
// Claude loads them for one session as a plugin that is made from the folder. Codex reads its
// skills from $CODEX_HOME/skills, so each Codex expert gets a directory of its own that links
// everything else back to the real one (see codexHome), with a profile for the instructions and
// the MCP servers. agy has no experts: it cannot load instructions or MCP servers for one session.
import { createHash } from "node:crypto";
import { appendFileSync, cpSync, existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, readlinkSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson } from "./common.mjs";
import { withFileLockSync, writeAtomic } from "./state-io.mjs";

const places = () => [
  join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "agent-msg/experts"),
  resolve(dirname(fileURLToPath(import.meta.url)), "../../experts"), // not in a copy on another machine
];
const TYPES = ["claude", "codex"];
const LEVELS = ["ask", "auto", "full"];
const isDirectory = (path) => Boolean(statSync(path, { throwIfNoEntry: false })?.isDirectory());
const list = (dir) => {
  try {
    return readdirSync(dir).filter((name) => !name.startsWith(".") && isDirectory(join(dir, name)));
  } catch {
    return [];
  }
};
const text = (value, length) => String(value ?? "").replace(/[\p{C}\s]+/gu, " ").trim().slice(0, length);

// Every expert: { name, dir, type, description, role, model, effort, access }.
export function experts() {
  const found = new Map();
  for (const place of places())
    for (const name of list(place)) {
      const dir = join(place, name);
      const settings = readJson(join(dir, "expert.json"), null);
      if (!settings || found.has(name) || !TYPES.includes(settings.type ?? "claude")) continue; // the first place wins
      found.set(name, {
        name,
        dir,
        type: settings.type ?? "claude",
        description: text(settings.description, 200),
        role: text(settings.role, 300),
        model: /^[\w.:\[\]-]{1,64}$/.test(settings.model ?? "") ? settings.model : "",
        effort: /^[\w-]{1,20}$/.test(settings.effort ?? "") ? settings.effort : "",
        access: LEVELS.includes(settings.access) ? settings.access : "",
        architect: settings.architect === true,
      });
    }
  return [...found.values()];
}

export const expert = (name) => experts().find((other) => other.name === name);

// The instructions of an expert.
export function expertText(name) {
  const found = expert(name);
  try {
    return found ? readFileSync(join(found.dir, "instructions.md"), "utf8").trim() : "";
  } catch {
    return "";
  }
}

const links = (path) => {
  try {
    return lstatSync(path).isSymbolicLink() ? readlinkSync(path) : null;
  } catch {
    return undefined; // nothing there
  }
};
const entries = (dir) => {
  try {
    return readdirSync(dir);
  } catch {
    return [];
  }
};

// A directory for Codex that is the real one, as links, apart from the skills: those of the user
// and those of the expert. Login, settings and conversations stay shared. Made again each time:
//  - SQLite keeps a journal beside the file that it opens; links for those, also before they
//    exist, keep it beside the real database, which is used by other Codex sessions at once;
//  - a file that Codex replaced instead of writing through the link, such as config.toml after
//    it saved a setting, is moved aside to diverged/ and linked again.
export function codexHome(dir, skills) {
  // Two processes that open the same expert at once would remove and make the same links:
  // one at a time. The lock is beside the directory, so that one is there first.
  mkdirSync(dirname(dir), { recursive: true });
  return withFileLockSync(dir, () => {
    const real = process.env.CODEX_HOME || join(homedir(), ".codex");
    mkdirSync(join(dir, "diverged"), { recursive: true, mode: 0o700 });
    const wanted = new Map(entries(real).filter((name) => name !== "skills").map((name) => [name, join(real, name)]));
    for (const name of [...wanted.keys()]) {
      if (/\.(sqlite|db)$/.test(name)) for (const end of ["-wal", "-shm", "-journal"]) wanted.set(name + end, join(real, name + end));
    }
    for (const [name, target] of wanted) {
      const path = join(dir, name);
      const now = links(path);
      if (now === target) continue;
      if (now === null) renameSync(path, join(dir, "diverged", `${name}.${Date.now()}`));
      else if (now !== undefined) rmSync(path);
      symlinkSync(target, path);
    }
    // Skills: the user's own in this directory, if any, and the expert's.
    rmSync(join(dir, "skills"), { recursive: true, force: true });
    mkdirSync(join(dir, "skills"));
    for (const name of entries(join(real, "skills"))) symlinkSync(join(real, "skills", name), join(dir, "skills", name));
    for (const name of entries(skills)) if (!existsSync(join(dir, "skills", name))) symlinkSync(join(skills, name), join(dir, "skills", name));
    try {
      inheritHookTrust(dir);
    } catch {} // the expert then asks about its hooks, as Codex does
    return dir;
  });
}

// The hash that Codex keeps in config.toml for a hook it trusts, under
// [hooks.state."<hooks file>:<event>:<group>:<handler>"] trusted_hash: SHA-256 of the hook as
// key-sorted, compact JSON, with Codex's defaults. Null for what is not checked here, such as a
// matcher or more fields, which then count as not trusted.
const snakeCase = (event) => event.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase();
const sorted = (value) => (Array.isArray(value) ? value.map(sorted) : value && typeof value === "object" ? Object.fromEntries(Object.keys(value).sort().map((key) => [key, sorted(value[key])])) : value);
export function hookHash(event, matcher, handler) {
  if (matcher !== undefined && matcher !== null) return null;
  if (!handler || handler.type !== "command" || typeof handler.command !== "string") return null;
  if (Object.keys(handler).some((key) => !["type", "command", "timeout", "async"].includes(key))) return null;
  if (handler.async !== undefined && typeof handler.async !== "boolean") return null;
  const short = ["SessionEnd", "Interrupt"].includes(event); // Codex gives these 1 to 3 seconds
  let timeout = handler.timeout ?? (short ? 1 : 600);
  if (!Number.isInteger(timeout)) return null;
  timeout = short ? Math.min(Math.max(timeout, 1), 3) : Math.max(timeout, 1);
  const identity = { event_name: snakeCase(event), hooks: [{ type: "command", command: handler.command, timeout, async: handler.async === true }] };
  return `sha256:${createHash("sha256").update(JSON.stringify(sorted(identity))).digest("hex")}`;
}

// Codex keys the trust of a hook by the path it found it at, so the same hooks.json, linked into
// the directory of an expert, would count as new. Where the user trusted a hook in the real
// directory and its content is still the same, add the same entry for this directory at the end of
// the real config.toml, as Codex itself writes it when the user trusts it there. Nothing else is
// changed, and hooks that are new or changed are still asked about.
function inheritHookTrust(home) {
  const real = process.env.CODEX_HOME || join(homedir(), ".codex");
  const [realHooks, config] = [join(real, "hooks.json"), join(real, "config.toml")];
  if (links(join(home, "hooks.json")) !== realHooks) return; // only a directory made by codexHome
  const hooks = JSON.parse(readFileSync(realHooks, "utf8")).hooks ?? {};
  const events = Object.fromEntries(Object.keys(hooks).map((event) => [snakeCase(event), event]));
  const text = readFileSync(config, "utf8");
  const entries = [];
  for (const [, key, trusted] of text.matchAll(/^\[hooks\.state\."([^"\\]*)"\]\s*\n\s*trusted_hash\s*=\s*"([^"]*)"/gm)) {
    const at = key.startsWith(`${realHooks}:`) && key.slice(realHooks.length + 1).match(/^([a-z_]+):(\d+):(\d+)$/);
    if (!at) continue;
    const [, label, group, handler] = at;
    const event = events[label];
    const found = event && hooks[event]?.[Number(group)];
    if (!found || hookHash(event, found.matcher, found.hooks?.[Number(handler)]) !== trusted) continue;
    entries.push([`[hooks.state.${JSON.stringify(`${join(home, "hooks.json")}:${label}:${group}:${handler}`)}]`, `trusted_hash = ${JSON.stringify(trusted)}`]);
  }
  const now = readFileSync(config, "utf8"); // again, just before writing
  const missing = entries.filter(([header]) => !now.includes(header));
  if (missing.length) appendFileSync(config, `${now.endsWith("\n") ? "" : "\n"}\n${missing.map((lines) => lines.join("\n")).join("\n\n")}\n`);
}

// MCP servers for a Codex profile, from mcp.json. A value written as ${NAME} comes from the
// environment, as for Claude; Codex passes on the variables named in env_vars.
function codexServers(dir) {
  const { mcpServers = {} } = readJson(join(dir, "mcp.json"), {});
  const value = JSON.stringify; // also a TOML string or array
  return Object.entries(mcpServers).flatMap(([name, server]) => {
    if (!/^[\w-]+$/.test(name) || typeof server !== "object") return [];
    const lines = [`[mcp_servers.${name}]`];
    if (server.url) lines.push(`url = ${value(String(server.url))}`);
    if (server.command) lines.push(`command = ${value(String(server.command))}`);
    if (Array.isArray(server.args)) lines.push(`args = ${value(server.args.map(String))}`);
    const env = Object.entries(server.env ?? {});
    const passed = env.filter(([key, given]) => given === `\${${key}}`).map(([key]) => key);
    const fixed = env.filter(([key, given]) => given !== `\${${key}}`);
    if (passed.length) lines.push(`env_vars = ${value(passed)}`);
    if (fixed.length) lines.push(`env = { ${fixed.map(([key, given]) => `${value(key)} = ${value(String(given))}`).join(", ")} }`);
    return [...lines, ""];
  });
}

// What Claude needs to start as the expert. The plugin is made again each time, so that changes
// to the folder count. It holds copies, because Claude does not follow links out of a plugin.
// The CODEX_HOME of an expert that runs as Codex, or undefined if there is no such expert.
export function expertCodexHome(name) {
  const found = expert(name);
  return found && file(`codex/${createHash("sha256").update(found.dir).digest("hex").slice(0, 12)}`);
}

// What an agent needs to start as the expert: { args, home }, where home is the CODEX_HOME of
// a Codex expert. "type" may differ from the one of the expert, as for the architect; its model
// and effort are then left out, because they name one of the other kind. "chosen" is the model
// and effort that the member gets, see modelFor in models.mjs, which may be the expert's own or
// one that the user chose instead; "" is the agent's default. Without it, the expert's own.
// "supports": which of them this CLI takes, see cliSupports.
export function expertOptions(name, type, chosen, supports = { model: true, effort: true }) {
  const found = expert(name);
  if (!found) return { args: [] };
  const id = createHash("sha256").update(found.dir).digest("hex").slice(0, 12);
  if (type && type !== found.type) Object.assign(found, { model: "", effort: "" });
  if (chosen) Object.assign(found, { model: chosen.model ?? "", effort: chosen.effort ?? "" });
  if (!supports.model) found.model = "";
  if (!supports.effort) found.effort = "";
  if ((type ?? found.type) === "codex") {
    const home = codexHome(expertCodexHome(name), join(found.dir, "skills"));
    const profile = "agent-msg-expert";
    const text = [`developer_instructions = ${JSON.stringify(expertText(name))}`, ...(found.model ? [`model = ${JSON.stringify(found.model)}`] : []), ...(found.effort ? [`model_reasoning_effort = ${JSON.stringify(found.effort)}`] : []), "", ...codexServers(found.dir)].join("\n");
    writeAtomic(join(home, `${profile}.config.toml`), text, { mode: 0o600 });
    return { home, args: ["--profile", profile] };
  }
  const plugin = file(`experts/${id}`);
  // Two teams may open the same expert at once: build aside, then rename into place, so that no two
  // processes ever delete and write the same folder (see §18 of docs/repo-isolation-design.md).
  const building = `${plugin}.${process.pid}.tmp`;
  const old = `${plugin}.${process.pid}.old`;
  rmSync(building, { recursive: true, force: true });
  mkdirSync(join(building, ".claude-plugin"), { recursive: true });
  writeFileSync(join(building, ".claude-plugin/plugin.json"), JSON.stringify({ name: `expert-${id}`, version: "1.0.0", description: found.description || found.name }));
  if (isDirectory(join(found.dir, "skills"))) cpSync(join(found.dir, "skills"), join(building, "skills"), { recursive: true, dereference: true });
  if (existsSync(join(found.dir, "mcp.json"))) cpSync(join(found.dir, "mcp.json"), join(building, ".mcp.json"));
  try {
    renameSync(plugin, old);
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
  }
  try {
    renameSync(building, plugin);
  } catch (error) {
    if (error.code !== "ENOTEMPTY" && error.code !== "EEXIST") throw error;
    rmSync(building, { recursive: true, force: true }); // another process just put the same in place
  }
  rmSync(old, { recursive: true, force: true });
  const instructions = join(found.dir, "instructions.md");
  return {
    args: [
      "--plugin-dir", plugin,
    ...(existsSync(instructions) ? ["--append-system-prompt-file", instructions] : []),
      ...(found.model ? ["--model", found.model] : []),
      ...(found.effort ? ["--effort", found.effort] : []),
    ],
  };
}
