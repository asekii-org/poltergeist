// Claude mod for the poltergeist plugin: a pane that shows the open session live,
// a readable row for each tool call, a status line while Claude controls the
// user's own desktop, and /poltergeist:setup without a model turn.
//
// The pane follows `poltergeist-mcp watch`, a child that streams a line of JSON
// whenever a session changes. Polling an MCP tool instead would run the user's
// own tool hooks each time; the one such call asks where the stream is.

import { atom, read, update } from "claude-code";
import type {
  Elements,
  EngineInterface,
  Register,
  ToolGroupCall,
} from "claude-code";

import type { Overview } from "../types";
import { replayArguments } from "../../shared/replay";
import { summary } from "../../shared/summary";

const SERVER = "plugin:poltergeist:poltergeist";
const TOOL_PREFIX = "mcp__plugin_poltergeist_poltergeist__";
const PANE = "poltergeist";
const TITLE = "Poltergeist";

const NOTHING: Overview = { sessions: [], session: null, revision: null };
const OVERVIEW = atom(
  { plugin: "poltergeist", key: "overview" } as const,
  NOTHING,
  { shape: "overview-1" },
);

// $.process.run's ceiling.
const SETUP_TIMEOUT_MS = 600_000;
const REPLAY_TIMEOUT_MS = 600_000;
// The terminal's cell in pixels, where it says; else about twice as high as wide.
const CELL = atom({ plugin: "engine", key: "cellPixels" } as const, undefined);
const CELL_RATIO = 2;
// An Image takes at most this many columns or rows.
const MAX_CELLS = 255;

// The picture of OVERVIEW's revision, too large to keep in the state.
let picture: { revision: string; png: string } | undefined;
// Ends the stream the pane follows; undefined while it follows none.
let stop: (() => void) | undefined;
// The person closed the pane, so it does not open by itself again.
let isDismissed = false;
let hasHinted = false;
let hasComparedVersions = false;

function debug($: EngineInterface, error: unknown): void {
  $.ui.log(
    `live view: ${error instanceof Error ? error.message : String(error)}`,
    { to: "debug" },
  );
}

async function show($: EngineInterface, line: string): Promise<void> {
  const { png, ...overview } = JSON.parse(line) as Overview & {
    png: string | null;
  };
  picture =
    png !== null && overview.revision !== null
      ? { revision: overview.revision, png }
      : undefined;
  await update($, OVERVIEW, () => overview);
  if (overview.sessions.length === 0) await $.ui.close({ id: PANE });
}

// Follows *session*, the newest when undefined, until the stream or the pane ends.
async function follow($: EngineInterface, session?: string): Promise<void> {
  stop?.();
  let isStopped = false;
  const end = () => {
    isStopped = true;
    void lines?.return(undefined as never);
  };
  let lines: ReturnType<EngineInterface["process"]["spawn"]> | undefined;
  stop = end;
  try {
    const { content, isError } = await $.mcp.call(
      SERVER,
      "viewer",
      {},
      { asApp: true },
    );
    const path = content[0]?.text;
    if (isError || typeof path !== "string" || isStopped) return;
    const argv = [
      `${$.plugin.root}/tools/serve`,
      "watch",
      path,
      ...(session === undefined ? [] : [session]),
    ];
    lines = $.process.spawn({ argv });
    let rest = "";
    for await (const { stream, text } of lines) {
      if (isStopped) break;
      if (stream !== "stdout") continue;
      const parts = (rest + text).split("\n");
      rest = parts.pop() ?? "";
      // only the newest matters
      const line = parts.at(-1);
      if (line !== undefined) await show($, line);
    }
  } catch (error) {
    debug($, error);
  } finally {
    if (stop === end) stop = undefined;
  }
}

// Opens the pane; returns whether the surface shows it now.
async function open($: EngineInterface): Promise<boolean> {
  const { isPlaced } = await $.ui.open({ id: PANE, title: TITLE });
  if (isPlaced && stop === undefined) void follow($);
  return isPlaced;
}

type Call = Pick<
  ToolGroupCall,
  "tool" | "input" | "output" | "isRunning" | "isErrored" | "isInterrupted"
>;

// Returns the line of a call of one of the plugin's tools.
function row(
  { Box, Text }: Pick<Elements["terminal"], "Box" | "Text">,
  call: Call,
) {
  const name = call.tool.slice(TOOL_PREFIX.length);
  // without output it has not run yet, such as while the person is asked
  const isPending = call.isRunning || call.output === undefined;
  const color = call.isErrored
    ? "error"
    : call.isInterrupted
      ? "warning"
      : isPending
        ? "inactive"
        : "success";
  return (
    <Box>
      <Box width={2} flexShrink={0}>
        <Text color={color}>●</Text>
      </Box>
      <Text wrap="truncate-end">
        <Text bold>{name.replace(/_/g, " ")}</Text>{" "}
        <Text dimColor>{summary(name, call.input)}</Text>
      </Text>
    </Box>
  );
}

async function setup($: EngineInterface, args: string) {
  $.ui.status("building the server…");
  try {
    const argv = [
      `${$.plugin.root}/tools/setup`,
      ...(args === "" ? [] : [args]),
    ];
    const { exitCode, stdout, stderr } = await $.process.run(argv, {
      timeoutMs: SETUP_TIMEOUT_MS,
    });
    const done =
      exitCode === 0 ? "Reconnect the server with /mcp." : "The setup failed.";
    return {
      text: [stdout.trimEnd(), stderr.trimEnd(), done]
        .filter((part) => part !== "")
        .join("\n"),
      exitCode,
    };
  } finally {
    $.ui.status(undefined);
  }
}

// Runs the server's command line, for a command that needs no model turn.
async function run($: EngineInterface, args: string[]) {
  const { exitCode, stdout, stderr } = await $.process.run(
    [`${$.plugin.root}/tools/serve`, ...args],
    { timeoutMs: REPLAY_TIMEOUT_MS },
  );
  return {
    text: [stdout.trimEnd(), stderr.trimEnd()]
      .filter((part) => part !== "")
      .join("\n"),
    exitCode,
  };
}

// Tells once when the server and the plugin are of different versions.
async function compareVersions($: EngineInterface): Promise<void> {
  if (hasComparedVersions) return;
  hasComparedVersions = true;
  const { stdout } = await $.process.run([`${$.plugin.root}/tools/outdated`]);
  if (stdout.trim() !== "") $.ui.toast(stdout.trim());
}

// A failed hook leaves the event to the markdown command or the engine.
function passOn<E, R>(
  _$: EngineInterface,
  e: E,
  next: { (e: E): R; called: boolean },
): R {
  return next(e);
}

export const register: Register = (on, options) => {
  on("command.run", { command: "poltergeist:setup" }, async ($, e, next) => {
    const args = e.args.trim();
    return args === "" || args === "live" ? setup($, args) : next(e);
  }).catch(passOn);

  on("command.run", { command: "poltergeist:replay" }, async ($, e, next) => {
    if (e.args.trim() === "") return next(e);
    $.ui.status("replaying…");
    try {
      return await run($, replayArguments(e.args));
    } finally {
      $.ui.status(undefined);
    }
  }).catch(passOn);

  on("command.run", { command: "poltergeist:macros" }, ($) =>
    run($, ["macros"]),
  ).catch(passOn);

  on("command.run", { command: "poltergeist:view" }, async ($) => {
    isDismissed = false;
    const isPlaced = await open($);
    return {
      text: isPlaced
        ? "Opened the live view."
        : "This window has no room for the live view.",
      isTextDisplayOnly: true,
    };
  }).catch(passOn);

  on("tool.call", async ($, e, next) => {
    const tool = String(e.tool);
    if (!tool.startsWith(TOOL_PREFIX)) return next(e);
    const ran = await next(e);
    if (ran.deny !== undefined || ran.isError === true) return ran;

    if (tool === `${TOOL_PREFIX}session_open`) {
      void compareVersions($).catch((error) => debug($, error));
      if ((e as { mode?: unknown }).mode === "live")
        $.ui.status("controls your desktop · Escape stops it");
      if (options.view !== "manual" && !isDismissed) {
        void open($).then(
          (isPlaced) => {
            if (isPlaced || hasHinted) return;
            hasHinted = true;
            $.ui.toast("/poltergeist:view shows the session live");
          },
          (error) => debug($, error),
        );
      }
    } else if (
      tool === `${TOOL_PREFIX}session_close` &&
      /\blive-\d/.test(ran.text ?? "")
    ) {
      $.ui.status(undefined);
    }
    return ran;
  }).catch(passOn);

  on("ui.close", async ($, e, next) => {
    const closed = await next(e);
    if (e.id === PANE) {
      stop?.();
      if (e.origin.kind === "person") isDismissed = true;
    }
    return closed;
  }).catch(passOn);

  // Calls fold into "Called … 3 times", often with the search that loaded the
  // tools; drawn instead, each has a line of its own. ctrl+o shows all.
  on("ui.render", { component: "ToolGroup" }, ($, e, next) => {
    const { calls, isExpanded } = e.props;
    const ours = calls.filter((call) => call.tool.startsWith(TOOL_PREFIX));
    const isOurs =
      ours.length > 0 &&
      calls.every((call) => ours.includes(call) || call.tool === "ToolSearch");
    if (isExpanded || !isOurs) return next(e);
    const ui = $.ui.resolve(e);
    return (
      <ui.Box flexDirection="column">
        {ours.map((call) => row(ui, call))}
      </ui.Box>
    );
  });

  on("ui.render", { component: "ToolUse" }, ($, e, next) =>
    e.props.tool.startsWith(TOOL_PREFIX) && !e.props.isExpanded
      ? row($.ui.resolve(e), e.props)
      : next(e),
  );

  on("ui.render", { component: "Pane", requestId: PANE }, async ($, e) => {
    const { Box, Button, Image, Text } = $.ui.resolve(e);
    const { sessions, session: shown, revision } = await read($, OVERVIEW);
    const session = sessions.find((one) => one.id === shown);
    if (session === undefined) return <Text dimColor>No session is open.</Text>;

    const { programs, windows } = session;
    const cell = await read($, CELL);
    const ratio = cell ? cell.height / cell.width : CELL_RATIO;
    const columns = Math.min(e.props.bodyColumns, MAX_CELLS);
    const lines =
      2 + windows.length + programs.length + (sessions.length > 1 ? 1 : 0);
    const room = Math.max(
      4,
      Math.min(e.props.scroll.bodyRows - lines, MAX_CELLS),
    );
    const rows = Math.min(
      room,
      Math.max(
        1,
        Math.round((columns * session.height) / session.width / ratio),
      ),
    );
    const width = Math.max(
      1,
      Math.min(
        columns,
        Math.round((rows * ratio * session.width) / session.height),
      ),
    );

    return (
      <Box flexDirection="column">
        {sessions.length > 1 && (
          <Box gap={1}>
            {sessions.map((one) => (
              <Button
                key={one.id}
                plain
                dimColor={one.id !== session.id}
                onPress={() => void follow($, one.id)}
              >
                {one.id}
              </Button>
            ))}
          </Box>
        )}
        <Box justifyContent="space-between">
          <Text
            color={session.isLive ? "warning" : undefined}
            dimColor={!session.isLive}
          >
            {session.isLive
              ? "your desktop, as Claude saw it last"
              : `${session.id} · ${session.width}×${session.height}`}
          </Text>
          <Button
            key="close-session"
            hotkey="x"
            dimColor
            onPress={async () => {
              await $.mcp.call(SERVER, "session_close", {
                session: session.id,
              });
              if (session.isLive) $.ui.status(undefined);
            }}
          >
            close session
          </Button>
        </Box>
        {picture !== undefined && picture.revision === revision ? (
          <Image
            source={{ png: picture.png }}
            columns={width}
            rows={rows}
            alt="This terminal shows no pictures (kitty and Ghostty do)."
          />
        ) : (
          <Text dimColor>No picture yet.</Text>
        )}
        {windows.map((window, index) => (
          <Text
            key={`w${index}`}
            wrap="truncate-end"
            dimColor={!window.isFocused}
          >
            {window.isFocused ? "▸" : " "} {window.title || "(untitled window)"}
          </Text>
        ))}
        {programs.map((program, index) => (
          <Text key={`p${index}`} wrap="truncate-end" dimColor>
            {"  "}
            {program.command} — {program.state}
          </Text>
        ))}
      </Box>
    );
  });
};
