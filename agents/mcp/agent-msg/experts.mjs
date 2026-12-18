// Experts: members whose instructions, skills, MCP servers and model are set up before. Each is a
// folder, in this repository (agents/experts) or only on this machine (~/.config/agent-msg/experts);
// one on this machine wins when both have the same name:
//   expert.json      { "type": "claude", "description", "role", "model", "access" }
//   instructions.md  how it works, added to its system prompt
//   skills/          skills only it uses
//   mcp.json         MCP servers only it uses, as { "mcpServers": { ... } }; write secrets as ${NAME}
//                    and keep them in the environment, never in the file
// Claude loads them for one session as a plugin that is made from the folder. Codex reads its
// skills from $CODEX_HOME/skills, so each Codex expert gets a directory of its own that links
// everything else back to the real one (see codexHome), with a profile for the instructions and
// the MCP servers. agy has no experts: it cannot load instructions or MCP servers for one session.
import { createHash } from "node:crypto";
import { cpSync, existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, readlinkSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson } from "./common.mjs";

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

// Every expert: { name, dir, type, description, role, model, access }.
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
  return dir;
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
// What an agent needs to start as the expert: { args, home }, where home is the CODEX_HOME of
// a Codex expert. "type" may differ from the one of the expert, as for the architect; its model
// is then left out, because it names one of the other kind.
export function expertOptions(name, type) {
  const found = expert(name);
  if (!found) return { args: [] };
  const id = createHash("sha256").update(found.dir).digest("hex").slice(0, 12);
  if (type && type !== found.type) found.model = "";
  if ((type ?? found.type) === "codex") {
    const home = codexHome(file(`codex/${id}`), join(found.dir, "skills"));
    const profile = "agent-msg-expert";
    const text = [`developer_instructions = ${JSON.stringify(expertText(name))}`, ...(found.model ? [`model = ${JSON.stringify(found.model)}`] : []), "", ...codexServers(found.dir)].join("\n");
    writeFileSync(join(home, `${profile}.config.toml.tmp`), text, { mode: 0o600 });
    renameSync(join(home, `${profile}.config.toml.tmp`), join(home, `${profile}.config.toml`));
    return { home, args: ["--profile", profile] };
  }
  const plugin = file(`experts/${id}`);
  rmSync(plugin, { recursive: true, force: true });
  mkdirSync(join(plugin, ".claude-plugin"), { recursive: true });
  writeFileSync(join(plugin, ".claude-plugin/plugin.json"), JSON.stringify({ name: `expert-${id}`, version: "1.0.0", description: found.description || found.name }));
  if (isDirectory(join(found.dir, "skills"))) cpSync(join(found.dir, "skills"), join(plugin, "skills"), { recursive: true, dereference: true });
  if (existsSync(join(found.dir, "mcp.json"))) cpSync(join(found.dir, "mcp.json"), join(plugin, ".mcp.json"));
  const instructions = join(found.dir, "instructions.md");
  return {
    args: [
      "--plugin-dir", plugin,
    ...(existsSync(instructions) ? ["--append-system-prompt-file", instructions] : []),
      ...(found.model ? ["--model", found.model] : []),
    ],
  };
}
