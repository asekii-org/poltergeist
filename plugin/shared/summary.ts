// One line about a call of the poltergeist tools, for its row in the transcript of
// either host.

type Fields = Record<string, unknown>;

const LIMIT = 100;

const text = (value: unknown): string =>
  typeof value === "string" ? value : "";
const quoted = (value: unknown): string => JSON.stringify(text(value));
const at = (f: Fields, x = "x", y = "y"): string =>
  f[x] === undefined ? "" : ` ${f[x]},${f[y]}`;
// where a pointer step goes: a control by name, or a position
const target = (f: Fields): string =>
  f.on === undefined ? at(f) : ` ${quoted(f.on)}`;
const list = (value: unknown): string =>
  Array.isArray(value) ? value.join(" ") : "";

function step(s: Fields): string {
  const action = text(s.action);
  const mods =
    Array.isArray(s.mods) && s.mods.length > 0 ? `${s.mods.join("+")}+` : "";
  switch (action) {
    case "type":
    case "commit":
    case "preedit":
      return `${action} ${quoted(s.text)}`;
    case "key":
      return text(s.keys);
    case "key_down":
    case "key_up":
      return `${action} ${text(s.keys)}`;
    case "click": {
      const button =
        s.button === undefined || s.button === "left" ? "" : `${s.button} `;
      return `${mods}${button}${s.count === 2 ? "double-click" : "click"}${target(s)}`;
    }
    case "drag":
      return `${mods}drag${at(s)} →${at(s, "to_x", "to_y")}`;
    case "wheel":
    case "swipe":
      return `${mods}${action} ${s.dx ?? 0},${s.dy ?? 0}${s.on === undefined ? "" : ` on${target(s)}`}`;
    case "sleep":
      return `sleep ${s.ms} ms`;
    default:
      return `${action}${target(s)}`;
  }
}

// Returns what the call of *tool* with *input* does, in a few words.
export function summary(tool: string, input: unknown): string {
  const f = (
    typeof input === "object" && input !== null ? input : {}
  ) as Fields;
  const parts: string[] = [];
  switch (tool) {
    case "session_open":
      // the mode may still be arriving: say nothing rather than the wrong desktop
      if (f.mode !== undefined)
        parts.push(f.mode === "live" ? "your own desktop" : "headless");
      break;
    case "launch":
      parts.push(list(f.command));
      break;
    case "input":
      if (f.window !== undefined) parts.push(text(f.window));
      for (const s of Array.isArray(f.steps) ? f.steps : [])
        parts.push(step((s ?? {}) as Fields));
      break;
    case "controls":
      if (f.window !== undefined) parts.push(text(f.window));
      if (f.filter !== undefined) parts.push(quoted(f.filter));
      break;
    case "screenshot":
      parts.push(
        text(f.window) ||
          (Array.isArray(f.region)
            ? `region ${f.region.join(",")}`
            : "whole screen"),
      );
      break;
    case "window":
      parts.push(`${text(f.action)} ${text(f.window)}`);
      break;
    case "wait":
      for (const name of [
        "window",
        "gone",
        "focused",
        "control",
        "holds",
        "clipboard",
        "log",
      ] as const)
        if (f[name] !== undefined) parts.push(`${name} ${quoted(f[name])}`);
      if (f.exited === true) parts.push(`exit of ${f.pid}`);
      break;
    case "record_save":
    case "replay":
      parts.push(text(f.name));
      if (typeof f.values === "object" && f.values !== null)
        parts.push(Object.keys(f.values).join(", "));
      break;
    case "drop":
      parts.push(`${list(f.paths) || quoted(f.text)} →${at(f)}`);
      break;
    case "clipboard_write":
      parts.push(quoted(f.text));
      break;
    case "program_log":
    case "program_stop":
      parts.push(String(f.pid ?? ""));
      break;
    case "configure":
      for (const name of ["layout", "scale", "sway"] as const)
        if (f[name] !== undefined) parts.push(`${name} ${f[name]}`);
      break;
  }
  const line = parts.join(" · ").replace(/\s+/g, " ").trim();
  const characters = [...line];
  return characters.length > LIMIT
    ? `${characters.slice(0, LIMIT - 1).join("")}…`
    : line;
}
