// Pi extension for the poltergeist plugin: registers the MCP server, asks before the
// agent controls the user's own desktop, shows the open session live above the editor
// and draws the plugin's calls in one line. The Pi counterpart of
// ../../claude/hooks/register.tsx; the skill, tools/ and shared/ serve both hosts.
//
// Calls from codemode scripts raise the same tool events as direct ones, so the
// confirmation covers them. Codemode lists them in its own way, not with the
// renderer here.

import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import type {
  ExtensionAPI,
  ExtensionContext,
} from "@earendil-works/pi-coding-agent";
import { Container, Text } from "@earendil-works/pi-tui";

import { replayArguments } from "../../shared/replay.ts";
import { summary } from "../../shared/summary.ts";
import {
  readSettings,
  SETTING_NAMES,
  SETTINGS,
  writeSetting,
} from "./settings.ts";
import { LiveView } from "./view.ts";

const SERVER = "poltergeist";
const TOOL_PREFIX = `mcp__${SERVER}__`;
const STATUS_KEY = "poltergeist";
// What a command printed, which only the user sees.
const REPORT_ENTRY = "poltergeist-report";

// Above the 120 seconds the `wait` and `launch` tools may take.
const TOOL_TIMEOUT_S = 180;
const SETUP_TIMEOUT_MS = 600_000;
const CLOSE_TIMEOUT_MS = 30_000;
const REPLAY_TIMEOUT_MS = 600_000;
const VERSION_TIMEOUT_MS = 5_000;

type Report = { text: string };

export default function poltergeist(pi: ExtensionAPI): void {
  const root = fileURLToPath(new URL("../..", import.meta.url)).replace(
    /\/$/,
    "",
  );
  const serve = `${root}/tools/serve`;
  const socket = join(
    process.env.XDG_RUNTIME_DIR || tmpdir(),
    `poltergeist-${randomUUID()}.sock`,
  );
  const view = new LiveView(serve, socket);
  // The user closed the view, so it does not open by itself again.
  let isDismissed = false;
  let hasWarned = false;

  // Registering again reconnects the server.
  const register = () => {
    const { live, width, height, layout, accessibility } = readSettings();
    pi.registerMcpServer(SERVER, {
      command: serve,
      env: {
        POLTERGEIST_SOCKET: socket,
        POLTERGEIST_LIVE: live,
        POLTERGEIST_WIDTH: width,
        POLTERGEIST_HEIGHT: height,
        POLTERGEIST_LAYOUT: layout,
        POLTERGEIST_ACCESSIBILITY: accessibility,
        POLTERGEIST_VISIBLE: process.env.POLTERGEIST_VISIBLE ?? "",
      },
      // For a host with no other tools, which need not look these up first.
      ...(process.env.POLTERGEIST_EXPOSURE === "direct" && {
        exposure: "direct" as const,
      }),
      timeout: TOOL_TIMEOUT_S,
      // For Claude's interface; the socket above takes its place.
      toolExposure: { viewer: "hidden" },
      description:
        "Runs, sees and drives Linux GUI programs in a headless Wayland session or on the running KDE Plasma desktop",
    });
  };
  register();

  const showLive = (ctx: ExtensionContext, isLive: boolean) =>
    ctx.ui.setStatus(
      STATUS_KEY,
      isLive
        ? ctx.ui.theme.fg("warning", "controls your desktop · Escape stops it")
        : undefined,
    );

  const report = (ctx: ExtensionContext, text: string) => {
    if (ctx.hasUI) pi.appendEntry<Report>(REPORT_ENTRY, { text });
    else console.log(text);
  };
  pi.registerEntryRenderer<Report>(
    REPORT_ENTRY,
    (entry) => new Text(entry.data?.text ?? "", 1, 0),
  );

  pi.on("tool_call", async (event, ctx) => {
    if (event.toolName !== `${TOOL_PREFIX}session_open`) return undefined;
    if (
      (event.input as { mode?: unknown }).mode !== "live" ||
      readSettings().live !== "ask"
    )
      return undefined;
    if (!ctx.hasUI)
      return {
        block: true,
        reason:
          "Controlling the user's own desktop needs their confirmation, and nobody can be asked here.",
      };
    const isAllowed = await ctx.ui.confirm(
      "Let the agent control your own desktop?",
      "It takes over the keyboard and pointer. Press Escape to stop it.",
    );
    return isAllowed
      ? undefined
      : {
          block: true,
          reason:
            "The user does not want their own desktop controlled. Use a nested session, or ask them.",
        };
  });

  pi.on("tool_result", async (event, ctx) => {
    if (!event.toolName.startsWith(TOOL_PREFIX) || event.isError || !ctx.hasUI)
      return undefined;
    if (event.toolName === `${TOOL_PREFIX}session_open`) {
      if ((event.input as { mode?: unknown }).mode === "live")
        showLive(ctx, true);
      if (!hasWarned && pi.getSettings().images?.blockImages) {
        hasWarned = true;
        ctx.ui.notify(
          "images.blockImages is on in Pi's settings: the model gets no screenshots",
          "warning",
        );
      }
      if (
        ctx.mode === "tui" &&
        readSettings().view === "auto" &&
        !isDismissed &&
        !view.isOpen
      )
        view.open(ctx);
    } else if (event.toolName === `${TOOL_PREFIX}session_close`) {
      const text = event.content
        .map((part) => (part.type === "text" ? part.text : ""))
        .join("\n");
      if (/\blive-\d/.test(text)) showLive(ctx, false);
    }
    return undefined;
  });

  pi.on("session_start", async (event, ctx) => {
    if (event.reason !== "startup" || ctx.mode !== "tui") return;
    const { stdout } = await pi.exec(`${root}/tools/outdated`, [], {
      timeout: VERSION_TIMEOUT_MS,
    });
    if (stdout.trim() !== "") ctx.ui.notify(stdout.trim(), "warning");
  });

  pi.on("session_shutdown", async (_event, ctx) => view.close(ctx));

  pi.registerToolRenderer((toolName, next) => {
    if (!toolName.startsWith(TOOL_PREFIX)) return next();
    const name = toolName.slice(TOOL_PREFIX.length);
    const whole = next();
    return {
      ...whole,
      renderCall: (args, theme, context) => {
        if (context.expanded && whole?.renderCall)
          return whole.renderCall(args, theme, context);
        const title = theme.fg(
          "toolTitle",
          theme.bold(name.replace(/_/g, " ")),
        );
        return new Text(
          `${title} ${theme.fg("muted", summary(name, args))}`,
          0,
          0,
        );
      },
      // Errors and ctrl+o show what the tool said.
      renderResult: (result, options, theme, context) => {
        if (!options.expanded && !context.isError) return new Container();
        if (whole?.renderResult)
          return whole.renderResult(result, options, theme, context);
        const text = result.content
          .map((part) => (part.type === "text" ? part.text : ""))
          .join("\n");
        return new Text(
          theme.fg(context.isError ? "error" : "toolOutput", text),
          0,
          0,
        );
      },
    };
  });

  const sessionCompletions = (prefix: string) => {
    const items = view.sessions
      .filter((id) => id.startsWith(prefix))
      .map((id) => ({ value: id, label: id }));
    return items.length > 0 ? items : null;
  };

  pi.registerCommand("poltergeist:setup", {
    description:
      "Build the poltergeist server; with `live`, also allow screenshots of the running desktop",
    getArgumentCompletions: (prefix) =>
      "live".startsWith(prefix) ? [{ value: "live", label: "live" }] : null,
    handler: async (args, ctx) => {
      const given = args.trim();
      ctx.ui.setStatus(
        STATUS_KEY,
        ctx.ui.theme.fg("accent", "building the server…"),
      );
      try {
        const { code, stdout, stderr } = await pi.exec(
          `${root}/tools/setup`,
          given === "" ? [] : [given],
          { timeout: SETUP_TIMEOUT_MS },
        );
        const done =
          code === 0 ? "The server reconnects now." : "The setup failed.";
        report(
          ctx,
          [stdout.trimEnd(), stderr.trimEnd(), done]
            .filter((part) => part !== "")
            .join("\n"),
        );
        if (code === 0) register();
      } finally {
        ctx.ui.setStatus(STATUS_KEY, undefined);
      }
    },
  });

  pi.registerCommand("poltergeist:view", {
    description:
      "Show the open session live above the editor, or hide it; with a session id, show that one",
    getArgumentCompletions: sessionCompletions,
    handler: async (args, ctx) => {
      if (ctx.mode !== "tui") {
        report(ctx, "The live view needs an interactive terminal.");
        return;
      }
      const session = args.trim() || undefined;
      isDismissed =
        view.isOpen && (session === undefined || session === view.shown);
      if (isDismissed) view.close(ctx);
      else view.open(ctx, session, (reason) => ctx.ui.notify(reason, "info"));
    },
  });

  pi.registerCommand("poltergeist:record", {
    description:
      "Do a task and save it as a macro: NAME TASK; /poltergeist:replay repeats it without a model",
    handler: async (args, ctx) => {
      if (!/^\S+\s+\S/.test(args.trim())) {
        report(ctx, "Give a name and the task: /poltergeist:record NAME TASK");
        return;
      }
      // the prompt both hosts share, without its front matter
      const prompt = readFileSync(`${root}/claude/commands/record.md`, "utf8")
        .replace(/^---\n[\s\S]*?\n---\n/, "")
        .replace("$ARGUMENTS", () => args.trim());
      pi.sendUserMessage(prompt);
    },
  });

  // Runs the server's command line and shows the user what it says.
  const run = async (ctx: ExtensionContext, args: string[]) => {
    const { stdout, stderr } = await pi.exec(serve, args, {
      timeout: REPLAY_TIMEOUT_MS,
    });
    report(
      ctx,
      [stdout.trimEnd(), stderr.trimEnd()]
        .filter((part) => part !== "")
        .join("\n"),
    );
  };

  pi.registerCommand("poltergeist:replay", {
    description:
      "Repeat a macro without a model: NAME [VALUE=TEXT]... [--visible] [--live]",
    handler: async (args, ctx) => {
      if (args.trim() === "") return run(ctx, ["macros"]);
      ctx.ui.setStatus(STATUS_KEY, ctx.ui.theme.fg("accent", "replaying…"));
      try {
        await run(ctx, replayArguments(args));
      } finally {
        ctx.ui.setStatus(STATUS_KEY, undefined);
      }
    },
  });

  pi.registerCommand("poltergeist:macros", {
    description:
      "List the macros of this project and yours, with the values they take",
    handler: async (_args, ctx) => run(ctx, ["macros"]),
  });

  pi.registerCommand("poltergeist:close", {
    description:
      "Close the open session and end its programs; with a session id, that one",
    getArgumentCompletions: sessionCompletions,
    handler: async (args, ctx) => {
      const session = args.trim() || view.shown;
      const argv = [
        "close",
        socket,
        ...(session === undefined ? [] : [session]),
      ];
      const { stdout, stderr } = await pi.exec(serve, argv, {
        timeout: CLOSE_TIMEOUT_MS,
      });
      const text =
        stdout.trim() || stderr.trim() || "The server did not answer.";
      if (/^closed live-\d/.test(text)) showLive(ctx, false);
      report(ctx, text);
    },
  });

  pi.registerCommand("poltergeist:settings", {
    description:
      "Change control of your own desktop, the live view, and the size, layout and accessibility of headless sessions",
    handler: async (_args, ctx) => {
      const settings = readSettings();
      if (!ctx.hasUI) {
        report(
          ctx,
          SETTING_NAMES.map(
            (name) => `${SETTINGS[name].title}: ${settings[name]}`,
          ).join("\n"),
        );
        return;
      }
      const rows = SETTING_NAMES.map(
        (name) => `${SETTINGS[name].title}: ${settings[name]}`,
      );
      const picked = await ctx.ui.select("Poltergeist", rows);
      const name = SETTING_NAMES[rows.indexOf(picked ?? "")];
      if (name === undefined) return;
      const { title, description, choices, check, variable } = SETTINGS[name];
      const prompt = `${title} (${description})`;
      const value = (
        choices
          ? await ctx.ui.select(prompt, [...choices])
          : await ctx.ui.input(prompt, settings[name])
      )?.trim();
      if (!value || value === settings[name]) return;
      const problem = check?.(value);
      if (problem !== undefined) {
        ctx.ui.notify(`${title}: ${problem}`, "error");
        return;
      }
      const restarts = name !== "view";
      if (
        restarts &&
        view.sessions.length > 0 &&
        !(await ctx.ui.confirm(
          "Close the open sessions?",
          "The server restarts with the new setting.",
        ))
      )
        return;
      writeSetting(name, value);
      if (restarts) {
        view.close(ctx);
        showLive(ctx, false);
        register();
      }
      const note = process.env[variable]
        ? `; ${variable} in the environment still wins`
        : "";
      ctx.ui.notify(`${title}: ${value}${note}`, "info");
    },
  });
}
