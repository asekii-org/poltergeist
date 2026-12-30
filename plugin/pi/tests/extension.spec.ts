// Run with `bun test plugin/pi/tests`. Pi is a fake; tools/serve is real or a script
// that stands for the server.
import { afterEach, beforeEach, expect, mock, test } from "bun:test";
import {
  accessSync,
  chmodSync,
  constants,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

let agentDir: string;
mock.module("@earendil-works/pi-coding-agent", () => ({
  getAgentDir: () => agentDir,
}));
mock.module("@earendil-works/pi-tui", () => ({
  Container: class {
    render = () => [];
  },
  Text: class {
    constructor(private text: string) {}
    render = () => this.text.split("\n");
  },
  Image: class {
    constructor(private data: string) {}
    render = () => [`<picture ${this.data}>`];
  },
  allocateImageId: () => 1,
  truncateToWidth: (text: string) => text,
}));
const { default: poltergeist } = await import("../extensions/index.ts");
const { LiveView } = await import("../extensions/view.ts");

const PLUGIN = join(import.meta.dir, "../..");
const ROOT = join(PLUGIN, "..");
const PREFIX = "mcp__poltergeist__";
const json = (path: string) =>
  JSON.parse(readFileSync(join(ROOT, path), "utf8"));
const theme = {
  fg: (_: string, text: string) => text,
  bold: (text: string) => text,
};

let handlers: Record<string, (event: any, ctx: any) => Promise<any>>;
let commands: Record<
  string,
  { handler: (args: string, ctx: any) => Promise<void> }
>;
let servers: { name: string; config: any }[];
let entries: string[];
let ran: string[][];
let resolver: (name: string, next: () => any) => any;
let statuses: (string | undefined)[];
let notices: string[];
let widgets: any[];
let answers: { confirm: boolean };
let asked: string[];
let piSettings: object;
let sent: string[];
let printed: string;

const ctx = (mode = "tui") => ({
  mode,
  hasUI: mode === "tui" || mode === "rpc",
  ui: {
    theme,
    setStatus: (_: string, text: string | undefined) => statuses.push(text),
    setWidget: (_: string, widget: any) => widgets.push(widget),
    notify: (text: string) => notices.push(text),
    confirm: async (title: string) => (asked.push(title), answers.confirm),
    select: async (
      _title: string,
      _options: string[],
    ): Promise<string | undefined> => undefined,
    input: async (): Promise<string | undefined> => undefined,
  },
});

const until = async (done: () => boolean) => {
  for (let i = 0; i < 200 && !done(); i++) await Bun.sleep(5);
  expect(done()).toBe(true);
};

beforeEach(() => {
  agentDir = mkdtempSync(join(tmpdir(), "poltergeist-"));
  handlers = {};
  commands = {};
  servers = [];
  entries = [];
  ran = [];
  statuses = [];
  notices = [];
  widgets = [];
  asked = [];
  sent = [];
  printed = "built\n";
  answers = { confirm: false };
  piSettings = {};
  for (const name of ["LIVE", "VIEW", "WIDTH", "HEIGHT", "LAYOUT"])
    delete process.env[`POLTERGEIST_${name}`];
  poltergeist({
    on: (name: string, handler: any) => (handlers[name] = handler),
    registerMcpServer: (name: string, config: any) =>
      servers.push({ name, config }),
    registerCommand: (name: string, command: any) => (commands[name] = command),
    registerToolRenderer: (given: any) => (resolver = given),
    registerEntryRenderer: () => {},
    appendEntry: (_: string, data: { text: string }) => entries.push(data.text),
    getSettings: () => piSettings,
    sendUserMessage: (text: string) => sent.push(text),
    exec: async (command: string, args: string[]) => {
      ran.push([command, ...args]);
      return {
        code: 0,
        stdout: args[0] === "close" ? "closed live-1\n" : printed,
        stderr: "",
      };
    },
  } as any);
});
afterEach(() => rmSync(agentDir, { recursive: true }));

const open = (mode?: string) => ({
  toolName: `${PREFIX}session_open`,
  input: mode ? { mode } : {},
  content: [],
  isError: false,
});

test("registers the server both hosts share", () => {
  expect(servers.map((server) => server.name)).toEqual(["poltergeist"]);
  const { command, timeout, env, toolExposure } = servers[0]!.config;
  accessSync(command, constants.X_OK);
  expect(timeout).toBeGreaterThan(120);
  expect(env).toMatchObject({
    POLTERGEIST_LIVE: "ask",
    POLTERGEIST_WIDTH: "1280",
    POLTERGEIST_LAYOUT: "us",
    POLTERGEIST_ACCESSIBILITY: "on",
    POLTERGEIST_VISIBLE: "",
  });
  expect(toolExposure.viewer).toBe("hidden");
  const claude = json("plugin/.claude-plugin/plugin.json").mcpServers
    .poltergeist.command;
  expect(claude.replace("${CLAUDE_PLUGIN_ROOT}", PLUGIN)).toBe(command);
});

test("the manifests agree and name files that exist", () => {
  const claude = json("plugin/.claude-plugin/plugin.json");
  const pi = json("package.json");
  const [entry] = json(".claude-plugin/marketplace.json").plugins;
  expect(pi.version).toBe(claude.version);
  expect(entry.name).toBe(claude.name);
  for (const path of [entry.source, ...pi.pi.extensions, ...pi.pi.skills])
    expect(existsSync(join(ROOT, path))).toBe(true);
  for (const path of [
    claude.commands,
    claude.skills,
    claude.hooks,
    claude.types,
  ])
    expect(existsSync(join(PLUGIN, path))).toBe(true);
  for (const path of json(".project.json").version_files)
    expect(existsSync(join(ROOT, path))).toBe(true);
});

test("the user confirms every live session", async () => {
  expect(await handlers.tool_call!(open(), ctx())).toBeUndefined();
  expect(
    await handlers.tool_call!({ ...open("live"), toolName: "other" }, ctx()),
  ).toBeUndefined();
  expect(asked).toEqual([]);

  expect((await handlers.tool_call!(open("live"), ctx())).block).toBe(true);
  answers.confirm = true;
  expect(await handlers.tool_call!(open("live"), ctx())).toBeUndefined();
  // a call from a codemode script, and over RPC
  expect(
    await handlers.tool_call!(
      { ...open("live"), parentToolCallId: "c1" },
      ctx("rpc"),
    ),
  ).toBeUndefined();
  expect(asked.length).toBe(3);

  // nobody can be asked
  expect((await handlers.tool_call!(open("live"), ctx("print"))).block).toBe(
    true,
  );
  process.env.POLTERGEIST_LIVE = "allow";
  expect(await handlers.tool_call!(open("live"), ctx("print"))).toBeUndefined();
  // a typo does not switch the question off
  process.env.POLTERGEIST_LIVE = "alow";
  expect((await handlers.tool_call!(open("live"), ctx("print"))).block).toBe(
    true,
  );
});

test("the footer says while the agent controls the desktop", async () => {
  process.env.POLTERGEIST_VIEW = "manual";
  await handlers.tool_result!(open(), ctx());
  expect(statuses).toEqual([]);
  await handlers.tool_result!(open("live"), ctx());
  expect(statuses.at(-1)).toContain("Escape stops it");
  const close = {
    toolName: `${PREFIX}session_close`,
    input: {},
    isError: false,
    content: [{ type: "text", text: "closed live-1" }],
  };
  await handlers.tool_result!(close, ctx());
  expect(statuses.at(-1)).toBeUndefined();
});

test("warns once when Pi withholds pictures from the model", async () => {
  process.env.POLTERGEIST_VIEW = "manual";
  piSettings = { images: { blockImages: true } };
  await handlers.tool_result!(open(), ctx());
  await handlers.tool_result!(open(), ctx());
  expect(notices.length).toBe(1);
  expect(notices[0]).toContain("blockImages");
});

test("a call is one line, with its output on an error or expanded", () => {
  expect(resolver("read", () => "theirs")).toBe("theirs");
  const renderers = resolver(`${PREFIX}launch`, () => undefined);
  const result = { content: [{ type: "text", text: "program 1" }] };
  expect(
    renderers
      .renderCall({ command: ["kcalc"] }, theme, { expanded: false })
      .render(80),
  ).toEqual(["launch kcalc"]);
  expect(
    renderers
      .renderResult(result, { expanded: false }, theme, { isError: false })
      .render(80),
  ).toEqual([]);
  expect(
    renderers
      .renderResult(result, { expanded: true }, theme, { isError: false })
      .render(80),
  ).toEqual(["program 1"]);
  expect(
    renderers
      .renderResult(result, { expanded: false }, theme, { isError: true })
      .render(80),
  ).toEqual(["program 1"]);
});

test("setup reports to the user and reconnects the server", async () => {
  await commands["poltergeist:setup"]!.handler(" live ", ctx());
  expect(ran[0]!.slice(-2)).toEqual([join(PLUGIN, "tools/setup"), "live"]);
  expect(entries[0]).toContain("built");
  expect(servers.length).toBe(2);
  expect(statuses.at(-1)).toBeUndefined();
});

test("a replay runs without the model, a recording is a task for it", async () => {
  await commands["poltergeist:replay"]!.handler("calc sum=2", ctx());
  expect(ran[0]!.slice(1)).toEqual(["replay", "calc", "-v", "sum=2"]);
  expect(entries[0]).toBe("built");
  expect(statuses.at(-1)).toBeUndefined();
  await commands["poltergeist:replay"]!.handler("", ctx());
  expect(ran[1]!.slice(1)).toEqual(["macros"]);
  expect(sent).toEqual([]);

  await commands["poltergeist:record"]!.handler("calc", ctx());
  expect(sent).toEqual([]);
  await commands["poltergeist:record"]!.handler("calc add $& and $1", ctx());
  expect(sent[0]).toMatch(/^Do the task/);
  expect(sent[0]).toContain("the task: calc add $& and $1\n");
  expect(sent[0]).toContain("record_save");
});

test("says at the start when the server is of another version", async () => {
  printed = "";
  await handlers.session_start({ reason: "startup" }, ctx());
  expect(notices).toEqual([]);
  printed = "The Poltergeist server is 1\n";
  await handlers.session_start({ reason: "startup" }, ctx());
  await handlers.session_start({ reason: "startup" }, ctx("rpc"));
  expect(notices).toEqual(["The Poltergeist server is 1"]);
});

test("closing the live session clears the footer", async () => {
  await commands["poltergeist:close"]!.handler("live-1", ctx());
  expect(ran[0]!.slice(1)).toEqual([
    "close",
    servers[0]!.config.env.POLTERGEIST_SOCKET,
    "live-1",
  ]);
  expect(entries).toEqual(["closed live-1"]);
  expect(statuses.at(-1)).toBeUndefined();
});

test("a setting is stored and reaches the server, a bad one is refused", async () => {
  const change = async (title: string, value: string) => {
    const ui = ctx();
    let calls = 0;
    ui.ui.select = async (_: string, options: string[]) => {
      const wanted = calls++ === 0 ? title : value;
      return options.find((option) => option.startsWith(wanted));
    };
    ui.ui.input = async () => value;
    await commands["poltergeist:settings"]!.handler("", ui);
  };
  await change("Control", "off");
  expect(servers.at(-1)!.config.env.POLTERGEIST_LIVE).toBe("off");
  await change("Session width", "1600");
  expect(servers.at(-1)!.config.env).toMatchObject({
    POLTERGEIST_LIVE: "off",
    POLTERGEIST_WIDTH: "1600",
  });
  await change("Session width", "12");
  expect(servers.length).toBe(3);
  expect(notices.at(-1)).toContain("from 240 to 8192");
  expect(
    JSON.parse(readFileSync(join(agentDir, "poltergeist.json"), "utf8")),
  ).toEqual({ live: "off", width: "1600" });
});

test("the live view draws what the server streams and goes with the last session", async () => {
  const session = {
    id: "nested-1",
    isLive: false,
    width: 1280,
    height: 800,
    programs: [{ command: "kcalc", state: "running" }],
    windows: [{ title: "KCalc", isFocused: true }],
  };
  const frame = JSON.stringify({
    sessions: [session],
    session: "nested-1",
    revision: "r1",
    png: "AAAA",
  });
  const gone = JSON.stringify({
    sessions: [],
    session: null,
    revision: null,
    png: null,
  });
  const script = join(agentDir, "serve");
  const release = join(agentDir, "release");
  writeFileSync(
    script,
    `#!/bin/sh\necho '${frame}'\nwhile [ ! -e ${release} ]; do sleep 0.01; done\necho '${gone}'\nsleep 5\n`,
  );
  chmodSync(script, 0o755);
  const view = new LiveView(script, "/run/x.sock");
  view.open(ctx() as any);
  await until(() => widgets.length === 1);
  const widget = widgets[0](
    { requestRender: () => {}, terminal: { rows: 50 } },
    theme,
  );
  expect(widget.render(100)).toEqual([
    "nested-1 · 1280×800 · /poltergeist:view hides",
    "<picture AAAA>",
    "▸ KCalc",
    "  kcalc — running",
  ]);
  writeFileSync(release, "");
  await until(() => widgets.length === 2);
  expect(widgets[1]).toBeUndefined();
  expect(view.isOpen).toBe(false);
});

test("the live view says why it cannot open", async () => {
  const script = join(agentDir, "serve");
  writeFileSync(script, "#!/bin/sh\necho no server >&2\nexit 1\n");
  chmodSync(script, 0o755);
  const reasons: string[] = [];
  new LiveView(script, "/run/x.sock").open(ctx() as any, undefined, (reason) =>
    reasons.push(reason),
  );
  await until(() => reasons.length === 1);
  expect(reasons).toEqual(["no server"]);
  expect(widgets).toEqual([undefined]);
});

test("serve names the setup command when the server is not built", () => {
  // an account without a built server either
  writeFileSync(
    join(agentDir, "getent"),
    "#!/bin/sh\necho user:x:1:1::/nonexistent:/bin/sh\n",
    { mode: 0o755 },
  );
  const env = {
    ...process.env,
    XDG_DATA_HOME: agentDir,
    PATH: `${agentDir}:${process.env.PATH}`,
  };
  const { exitCode, stderr } = Bun.spawnSync([join(PLUGIN, "tools/serve")], {
    env,
  });
  expect(exitCode).toBe(1);
  expect(stderr.toString()).toContain("run /poltergeist:setup");
});
