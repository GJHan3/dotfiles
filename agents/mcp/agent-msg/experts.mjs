// Experts: members whose instructions, skills, MCP servers and model are set up before. Each is a
// folder, in this repository (agents/experts) or only on this machine (~/.config/agent-msg/experts);
// one on this machine wins when both have the same name:
//   expert.json      { "type": "claude", "description", "role", "model", "access" }
//   instructions.md  how it works, added to its system prompt
//   skills/          skills only it uses
//   mcp.json         MCP servers only it uses, as { "mcpServers": { ... } }; write secrets as ${NAME}
//                    and keep them in the environment, never in the file
// For one session, Claude loads them as a plugin that is made from the folder.
import { createHash } from "node:crypto";
import { cpSync, existsSync, mkdirSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson } from "./common.mjs";

const places = () => [
  join(process.env.XDG_CONFIG_HOME || join(homedir(), ".config"), "agent-msg/experts"),
  resolve(dirname(fileURLToPath(import.meta.url)), "../../experts"), // not in a copy on another machine
];
const TYPES = ["claude"]; // the others cannot load skills for one session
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
      if (!settings || found.has(name)) continue; // the first place wins
      found.set(name, {
        name,
        dir,
        type: TYPES.includes(settings.type) ? settings.type : "claude",
        description: text(settings.description, 200),
        role: text(settings.role, 300),
        model: /^[\w.:\[\]-]{1,64}$/.test(settings.model ?? "") ? settings.model : "",
        access: LEVELS.includes(settings.access) ? settings.access : "",
      });
    }
  return [...found.values()];
}

export const expert = (name) => experts().find((other) => other.name === name);

// What Claude needs to start as the expert. The plugin is made again each time, so that changes
// to the folder count. It holds copies, because Claude does not follow links out of a plugin.
export function expertOptions(name) {
  const found = expert(name);
  if (!found) return [];
  const id = createHash("sha256").update(found.dir).digest("hex").slice(0, 12);
  const plugin = file(`experts/${id}`);
  rmSync(plugin, { recursive: true, force: true });
  mkdirSync(join(plugin, ".claude-plugin"), { recursive: true });
  writeFileSync(join(plugin, ".claude-plugin/plugin.json"), JSON.stringify({ name: `expert-${id}`, version: "1.0.0", description: found.description || found.name }));
  if (isDirectory(join(found.dir, "skills"))) cpSync(join(found.dir, "skills"), join(plugin, "skills"), { recursive: true, dereference: true });
  if (existsSync(join(found.dir, "mcp.json"))) cpSync(join(found.dir, "mcp.json"), join(plugin, ".mcp.json"));
  const instructions = join(found.dir, "instructions.md");
  return [
    "--plugin-dir", plugin,
    ...(existsSync(instructions) ? ["--append-system-prompt-file", instructions] : []),
    ...(found.model ? ["--model", found.model] : []),
  ];
}
