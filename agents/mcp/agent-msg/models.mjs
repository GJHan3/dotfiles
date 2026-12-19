// Which model, and how hard it thinks, a new member of a team gets: by its role and its type, as the
// user set it in the sidebar (team.json "models"), or as asked for once on a proposal. An empty
// model or effort is "Default": the agent's own default, without any argument. See
// docs/agent-models-design.md. Nothing here depends on the sidebar.
import { execFile, execFileSync } from "node:child_process";
import { readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { file, readJson, readSettings } from "./common.mjs";
import { DESIGNERS, DEVELOPERS, LEADS, REVIEWERS, TESTERS, VERIFIERS } from "./roles.mjs";

export const MODEL_TYPES = ["claude", "codex"];
export const ROLE_KEYS = ["architect", "developer", "tester", "reviewer", "designer", "lead", "other"];
const ARCHITECTS = /架构|architect/i;
const DAY = 24 * 3600 * 1000;
const NAME = /^[\w.:\[\]-]{1,64}$/; // a model, also one the user typed; it goes on a command line

// The list of models that ships with agent-msg: what the CLIs cannot tell, see models.json.
export const MODELS = (() => {
  try {
    return JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), "models.json"), "utf8"));
  } catch {
    return { claude: [], codex: [], efforts: {}, errors: [] };
  }
})();

// What the user decided for the first version (#1085): only testers get a cheaper model; every
// other role follows the agent's default. team.json "models" replaces it as a whole once saved.
export const DEFAULT_MODELS = {
  tester: { codex: { model: "gpt-6.2-sol", effort: "low" }, claude: { model: "sonnet", effort: "low" } },
};

// The role of a member for its model: by the marks that agent-msg sets, then by its name, and by
// its role only when the name says nothing.
export function roleKey({ name = "", role = "", architect = false, lead = false, coordinator = false } = {}) {
  if (architect) return "architect";
  if (coordinator) return "lead";
  const by = (text, order) => order.find(([, pattern]) => pattern.test(text))?.[0];
  const named = by(name, [["tester", TESTERS], ["tester", VERIFIERS], ["reviewer", REVIEWERS], ["designer", DESIGNERS], ["lead", LEADS], ["architect", ARCHITECTS], ["developer", DEVELOPERS]]);
  if (named) return named;
  if (lead) return "lead";
  // A role says "按架构的设计实现" for a developer: what it does comes before whom it follows.
  return by(role, [["tester", TESTERS], ["tester", VERIFIERS], ["reviewer", REVIEWERS], ["lead", LEADS], ["developer", DEVELOPERS], ["designer", DESIGNERS]]) ?? "other";
}

const clean = (value) => (typeof value === "string" && NAME.test(value) ? value : "");
const pair = (value) => ({ model: clean(value?.model), effort: clean(value?.effort) });

// The models of the user's settings: team.json "models", or DEFAULT_MODELS until it has one.
export const savedModels = (settings = readSettings()) => (settings && typeof settings.models === "object" && settings.models ? settings.models : DEFAULT_MODELS);

// { model, effort, source } for a member: what the user chose for it once, then its expert's own,
// then the settings, then the agent's default. source: "once", "expert", "settings" or "default".
export function modelFor({ key = "other", type, expert, once, settings = readSettings() } = {}) {
  if (once && (once.model !== undefined || once.effort !== undefined)) return { ...pair(once), source: "once" };
  if (expert && (expert.model || expert.effort) && (!expert.type || expert.type === type)) return { ...pair(expert), source: "expert" };
  const set = pair(savedModels(settings)?.[key]?.[type]);
  return set.model || set.effort ? { ...set, source: "settings" } : { model: "", effort: "", source: "default" };
}

// "model·effort" for a list, or "Default".
export const modelLabel = ({ model, effort } = {}) => (model || effort ? [model || "Default", effort].filter(Boolean).join("·") : "Default");

// --- what each CLI accepts ---

const runQuiet = (program, args, timeout = 10000) => {
  try {
    return execFileSync(program, args, { encoding: "utf8", timeout, stdio: ["ignore", "pipe", "pipe"] });
  } catch (error) {
    return error.code === "ENOENT" ? null : String(error.stdout ?? "") + String(error.stderr ?? "");
  }
};
const FLAGS = { claude: { model: /--model\b/, effort: /--effort\b/ }, codex: { model: /(^|\s)-m\b|--model\b/, effort: /(^|\s)-c\b|--config\b/ } };

// { model, effort }: whether this version of the CLI takes them, from its --help, kept per
// version in the state directory. A CLI that is not found or says nothing counts as taking both:
// it is not ours to guess, and an agent that cannot start shows that anyway.
export function cliSupports(type) {
  if (!FLAGS[type]) return { model: false, effort: false };
  const version = (runQuiet(type, ["--version"], 5000) ?? "").trim().split("\n")[0];
  const cache = readJson(file("model-cli.json"), {});
  if (version && cache[type]?.version === version) return { model: cache[type].model, effort: cache[type].effort };
  const help = version ? runQuiet(type, ["--help"]) ?? "" : "";
  const found = help.trim() ? { model: FLAGS[type].model.test(help), effort: FLAGS[type].effort.test(help) } : { model: true, effort: true };
  if (version && help.trim()) {
    try {
      writeFileSync(`${file("model-cli.json")}.tmp`, JSON.stringify({ ...cache, [type]: { version, ...found } }));
      renameSync(`${file("model-cli.json")}.tmp`, file("model-cli.json"));
    } catch {}
  }
  return found;
}

// The arguments that set the model and the effort, only those that the CLI takes; none for Default.
export function modelArgs(type, { model = "", effort = "" } = {}, supports) {
  [model, effort] = [clean(model), clean(effort)];
  if (!model && !effort) return [];
  supports ??= cliSupports(type);
  if (type === "claude") return [...(model && supports.model ? ["--model", model] : []), ...(effort && supports.effort ? ["--effort", effort] : [])];
  // For this run only; ~/.codex/config.toml is not changed.
  if (type === "codex") return [...(model && supports.model ? ["-m", model] : []), ...(effort && supports.effort ? ["-c", `model_reasoning_effort=${JSON.stringify(effort)}`] : [])];
  return [];
}

// --- the models to choose from ---

const tierOf = (type, id) => MODELS[type]?.find((entry) => entry.id === id)?.tier;
const levels = (list) => (Array.isArray(list) ? list.map((level) => (typeof level === "string" ? level : level?.effort ?? level?.reasoning_effort)).filter((level) => typeof level === "string") : []);

// The models of `codex debug models`, as the cache keeps them: [{ id, label, efforts, effort }].
function parseCodex(text) {
  const data = JSON.parse(text);
  const list = Array.isArray(data) ? data : data?.models ?? data?.data ?? [];
  if (!Array.isArray(list)) throw new Error("no list of models");
  const models = list
    .filter((entry) => entry && typeof entry.slug === "string" && NAME.test(entry.slug) && (entry.visibility === undefined || entry.visibility === "list"))
    .sort((a, b) => (a.priority ?? 0) - (b.priority ?? 0))
    .map((entry) => ({ id: entry.slug, label: typeof entry.display_name === "string" ? entry.display_name : entry.slug, efforts: levels(entry.supported_reasoning_levels), effort: typeof entry.default_reasoning_level === "string" ? entry.default_reasoning_level : "" }));
  if (!models.length) throw new Error("no models listed");
  return models;
}

// The cached list of Codex, or undefined when there is none or it cannot be read.
export function codexCache() {
  const cache = readJson(file("models-codex.json"), null);
  return Array.isArray(cache?.models) && cache.models.length && cache.models.every((entry) => entry && NAME.test(entry.id ?? "")) ? cache : undefined;
}

// Runs `codex debug models` at most once a day (or now with force), and keeps what it lists in the
// state directory. A failure keeps the list there was. Resolves to whether there is a fresh one.
export function refreshCodexCatalog({ force = false } = {}) {
  const cache = readJson(file("models-codex.json"), null);
  if (!force && cache?.time && Date.now() - cache.time < DAY) return Promise.resolve(Boolean(codexCache()));
  return new Promise((resolve) =>
    execFile("codex", ["debug", "models"], { timeout: 20000, maxBuffer: 4 << 20 }, (error, stdout) => {
      let models;
      try {
        if (error) throw error;
        models = parseCodex(stdout);
      } catch {
        // Tried today: not again before tomorrow, but the old list stays.
        try {
          writeFileSync(`${file("models-codex.json")}.tmp`, JSON.stringify({ ...(cache ?? {}), time: Date.now(), failed: true }));
          renameSync(`${file("models-codex.json")}.tmp`, file("models-codex.json"));
        } catch {}
        return resolve(false);
      }
      try {
        writeFileSync(`${file("models-codex.json")}.tmp`, JSON.stringify({ time: Date.now(), models }));
        renameSync(`${file("models-codex.json")}.tmp`, file("models-codex.json"));
      } catch {}
      resolve(true);
    }),
  );
}

// The models to choose from: [{ id, label, tier, efforts, effort, recommend }], dearest first.
// tier is undefined for a Codex model that models.json does not know. "stale": the list of Codex
// could not be read, so it comes from models.json and may be out of date.
export function catalog(type) {
  const efforts = MODELS.efforts?.[type] ?? [];
  const known = (MODELS[type] ?? []).map(({ id, label, tier, recommend }) => ({ id, label: label ?? id, tier, efforts, effort: "", recommend: recommend ?? [] }));
  if (type !== "codex") return Object.assign(known, { stale: false });
  const cache = codexCache();
  if (!cache) return Object.assign(known, { stale: true });
  const listed = cache.models.map(({ id, label, efforts: own, effort }) => ({ id, label: label || id, tier: tierOf(type, id), efforts: own?.length ? own : efforts, effort: effort ?? "", recommend: MODELS.codex?.find((entry) => entry.id === id)?.recommend ?? [] }));
  // Dearest first; models without a tier keep the order of Codex, after those with one.
  const order = (entry) => entry.tier ?? 0;
  return Object.assign(listed.map((entry, index) => ({ entry, index })).sort((a, b) => order(b.entry) - order(a.entry) || a.index - b.index).map(({ entry }) => entry), { stale: false });
}

// Whether a member can start with this model and effort, before it is started. { ok, note, effort }:
// note says in Chinese what is wrong, and effort is the one to use instead when the model does not
// take the one asked for ("" for its default).
export function checkModel(type, { model = "", effort = "" } = {}) {
  if (!model && !effort) return { ok: true, note: "", effort: "" };
  if ((model && !NAME.test(model)) || (effort && !NAME.test(effort))) return { ok: false, note: "模型或强度的名字不对", effort: "" };
  const list = catalog(type);
  const found = model && list.find(({ id }) => id === model);
  if (type === "claude" && model && !found && !/^claude-[\w.\[\]-]+$/.test(model)) return { ok: false, note: `${model} 不是 Claude 的模型别名，也不像完整的模型名，可能开不起来`, effort };
  if (type === "codex" && model && !found) return { ok: false, note: `${model} 不在 Codex 的模型清单里，可能开不起来${list.stale ? "（清单可能过时）" : ""}`, effort };
  const efforts = found?.efforts?.length ? found.efforts : MODELS.efforts?.[type] ?? [];
  if (effort && efforts.length && !efforts.includes(effort)) {
    const instead = found?.effort ?? "";
    return { ok: false, note: `${model || type} 不支持强度 ${effort}，改用${instead ? ` ${instead}` : "默认强度"}`, effort: instead };
  }
  return { ok: true, note: "", effort };
}

// The line of a screen that says the model is the problem, or "".
export function modelProblem(screenText) {
  const patterns = (MODELS.errors ?? []).flatMap((source) => {
    try {
      return [new RegExp(source, "i")];
    } catch {
      return [];
    }
  });
  return String(screenText ?? "").split("\n").map((line) => line.trim()).find((line) => line && patterns.some((pattern) => pattern.test(line))) ?? "";
}
