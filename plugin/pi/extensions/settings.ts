// What the user chose, in poltergeist.json in Pi's agent folder; the counterpart of
// `userConfig` in ../../.claude-plugin/plugin.json. An environment variable of the
// same name wins over the file.

import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { getAgentDir } from "@earendil-works/pi-coding-agent";

export type Settings = {
  live: string;
  view: string;
  width: string;
  height: string;
  layout: string;
  accessibility: string;
};
export type SettingName = keyof Settings;

type Setting = {
  title: string;
  description: string;
  variable: string;
  default: string;
  // The values to pick from; free text without.
  choices?: readonly string[];
  // Says what is wrong with a value, undefined when nothing is.
  check?: (value: string) => string | undefined;
};

const pixels = (value: string) => {
  const number = Number(value);
  return Number.isInteger(number) && number >= 240 && number <= 8192
    ? undefined
    : "a whole number from 240 to 8192";
};

export const SETTINGS: Record<SettingName, Setting> = {
  live: {
    title: "Control of your own desktop",
    description: "ask: confirm each time; allow: never ask; off: never",
    variable: "POLTERGEIST_LIVE",
    default: "ask",
    choices: ["ask", "allow", "off"],
  },
  view: {
    title: "Live view",
    description:
      "auto: show a session when the agent opens one; manual: only on /poltergeist:view",
    variable: "POLTERGEIST_VIEW",
    default: "auto",
    choices: ["auto", "manual"],
  },
  width: {
    title: "Session width",
    description: "of a headless session, in pixels",
    variable: "POLTERGEIST_WIDTH",
    default: "1280",
    check: pixels,
  },
  height: {
    title: "Session height",
    description: "of a headless session, in pixels",
    variable: "POLTERGEIST_HEIGHT",
    default: "800",
    check: pixels,
  },
  layout: {
    title: "Keyboard layout",
    description: "of a headless session: an xkb layout such as us, be or fr",
    variable: "POLTERGEIST_LAYOUT",
    default: "us",
    check: (value) =>
      /^[a-z]+$/.test(value) ? undefined : "an xkb layout such as us, be or fr",
  },
  accessibility: {
    title: "Controls by name",
    description:
      "on: programs in a headless session report their buttons and fields; off: only when the agent asks for it",
    variable: "POLTERGEIST_ACCESSIBILITY",
    default: "on",
    choices: ["on", "off"],
  },
};

export const SETTING_NAMES = Object.keys(SETTINGS) as SettingName[];

const path = () => join(getAgentDir(), "poltergeist.json");

function stored(): Partial<Record<SettingName, unknown>> {
  let text: string;
  try {
    text = readFileSync(path(), "utf8");
  } catch {
    return {};
  }
  try {
    const found: unknown = JSON.parse(text);
    return typeof found === "object" && found !== null ? found : {};
  } catch (error) {
    throw new Error(
      `poltergeist: ${path()}: ${error instanceof Error ? error.message : error}`,
    );
  }
}

function isValid(name: SettingName, value: string): boolean {
  const { choices, check } = SETTINGS[name];
  return (choices?.includes(value) ?? true) && check?.(value) === undefined;
}

// Returns the settings in force; an invalid value counts as unset, so that a typo
// never switches the confirmation off.
export function readSettings(): Settings {
  const file = stored();
  const settings = {} as Settings;
  for (const name of SETTING_NAMES) {
    const { variable, default: fallback } = SETTINGS[name];
    settings[name] =
      [process.env[variable], file[name]]
        .filter((value) => value !== undefined && value !== "")
        .map(String)
        .find((value) => isValid(name, value)) ?? fallback;
  }
  return settings;
}

export function writeSetting(name: SettingName, value: string): void {
  writeFileSync(
    path(),
    `${JSON.stringify({ ...stored(), [name]: value }, null, 2)}\n`,
  );
}
