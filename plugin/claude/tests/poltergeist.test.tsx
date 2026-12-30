import type { On } from "claude-code";
import { expect, test } from "claude-code/testing";

const PREFIX = "mcp__plugin_poltergeist_poltergeist__";
// A transparent pixel.
const PNG =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";

const SESSION = {
  id: "nested-1",
  isLive: false,
  width: 1280,
  height: 800,
  programs: [{ command: "kcalc", state: "running" }],
  windows: [{ title: "KCalc", isFocused: true }],
};

const PANE = {
  plugin: "poltergeist",
  component: "Pane",
  requestId: "poltergeist",
  surface: "terminal",
  props: {
    title: "Poltergeist",
    isFocused: false,
    bodyColumns: 80,
    placement: "dock",
    scroll: { offset: 0, bodyRows: 40 },
    view: {},
  },
} as const;

const line = (sessions: object[]) => {
  const last = sessions.at(-1) as { id: string } | undefined;
  return (
    JSON.stringify({
      sessions,
      session: last?.id ?? null,
      revision: last ? "r1" : null,
      png: last ? PNG : null,
    }) + "\n"
  );
};

// Stands for the engine and the server beneath the plugin; `watch` streams *pieces*.
function engine(on: On, pieces: string[], isPlaced = true) {
  const seen = {
    opened: 0,
    closed: 0,
    status: [] as (string | undefined)[],
    toasts: [] as (string | undefined)[],
    calls: [] as string[],
    argv: [] as (readonly string[])[],
  };
  on("tool.call", () => ({ result: {} }));
  on("ui.open", () => {
    seen.opened++;
    return { value: isPlaced ? { isPlaced } : { isPlaced, reason: "narrow" } };
  });
  on("ui.close", () => {
    seen.closed++;
    return { value: undefined };
  });
  on("ui.status", (_, e) => {
    seen.status.push(e.text);
    return { value: undefined };
  });
  on("ui.toast", (_, e) => {
    seen.toasts.push(e.text);
    return { value: undefined };
  });
  on("mcp.call", (_, e) => {
    seen.calls.push(e.tool);
    return {
      value: {
        content: [{ type: "text", text: "/run/view.sock" }],
        isError: false,
      },
    };
  });
  on("process.spawn", async function* (_, e) {
    seen.argv.push(e.argv);
    for (const text of pieces) yield { stream: "stdout", text };
    return { value: { code: 0, signal: null } };
  });
  return seen;
}

// Lets the mod's unawaited work run on.
async function settle(turns = 200) {
  for (let i = 0; i < turns; i++) await Promise.resolve();
}
async function until(done: () => boolean) {
  for (let i = 0; i < 100 && !done(); i++) await settle();
  expect(done()).toBe(true);
}

test("opening a session opens the pane and follows it", async ($, on) => {
  const whole = line([SESSION]);
  // a line arrives in pieces
  const seen = engine(on, [whole.slice(0, 50), whole.slice(50)]);
  await $.tool.call({ tool: `${PREFIX}session_open` });
  await until(() => seen.argv.length === 1);
  expect(seen.argv[0]?.slice(1)).toEqual(["watch", "/run/view.sock"]);
  await settle();

  const ui = await $.ui.mount(PANE);
  const image = await ui.find({ type: "Image" });
  // 80 columns of 16:10 at two to one cells
  expect(image?.props.columns).toBe(80);
  expect(image?.props.rows).toBe(25);
  expect(await ui.find({ type: "Text", text: /KCalc/ })).toBeDefined();

  await ui.press({ key: "close-session" });
  expect(seen.calls).toContain("session_close");
  await ui.unmount();
});

test("a pane without room hints at the command once and follows nothing", async ($, on) => {
  const seen = engine(on, [], false);
  await $.tool.call({ tool: `${PREFIX}session_open` });
  await until(() => seen.toasts.length === 1);
  await $.tool.call({ tool: `${PREFIX}session_open` });
  await until(() => seen.opened === 2);
  await settle();
  expect(seen.toasts.length).toBe(1);
  expect(seen.argv).toEqual([]);
});

test("the pane closes with the last session", async ($, on) => {
  const seen = engine(on, [line([SESSION]), line([])]);
  await $.tool.call({ tool: `${PREFIX}session_open` });
  await until(() => seen.closed === 1);
});

test("a live session shows in the status line", async ($, on) => {
  const seen = engine(on, []);
  await $.tool.call({ tool: `${PREFIX}session_open`, mode: "live" });
  await until(() => seen.status.length > 0);
  expect(seen.status.at(-1)).toMatch(/Escape stops it/);
});

test("other tools leave the server alone", async ($, on) => {
  const seen = engine(on, []);
  await $.tool.call({ tool: "Bash", command: "ls" });
  await settle();
  expect(seen.opened).toBe(0);
  expect(seen.calls).toEqual([]);
});

test("a tool row says what the call does", async ($, on) => {
  engine(on, []);
  const input = {
    window: "kcalc",
    steps: [
      { action: "click", x: 4, y: 5, count: 2 },
      { action: "type", text: "1+1" },
      { action: "key", keys: "Return" },
    ],
  };
  const ui = await $.ui.mount({
    plugin: "poltergeist",
    component: "ToolUse",
    requestId: "t1",
    surface: "terminal",
    props: {
      tool_use_id: "t1",
      tool: `${PREFIX}input`,
      input,
      isRunning: false,
      isErrored: false,
      isInterrupted: false,
    },
  });
  expect(
    await ui.find({
      type: "Text",
      text: /kcalc · double-click 4,5 · type "1\+1" · Return/,
    }),
  ).toBeDefined();
  await ui.unmount();
});

test("a group of the calls has a line for each, another stays folded", async ($, on) => {
  engine(on, []);
  on("ui.render", { component: "ToolGroup" }, ($, e) => {
    const { Text } = $.ui.resolve(e);
    return <Text>folded</Text>;
  });
  const call = (tool: string, input: object = {}) => ({
    tool,
    input,
    isRunning: false,
    isErrored: false,
    isInterrupted: false,
  });
  const isFolded = async (
    calls: ReturnType<typeof call>[],
    isExpanded = false,
  ) => {
    const ui = await $.ui.mount({
      plugin: "poltergeist",
      component: "ToolGroup",
      requestId: "group",
      surface: "terminal",
      props: { calls, isActive: false, isExpanded },
    });
    const folded = await ui.find({ type: "Text", text: /folded/ });
    const launch = await ui.find({ type: "Text", text: /launch kcalc/ });
    await ui.unmount();
    expect((folded === undefined) === (launch !== undefined)).toBe(true);
    return folded !== undefined;
  };
  const launch = call(`${PREFIX}launch`, { command: ["kcalc"] });
  expect(await isFolded([call("ToolSearch"), launch])).toBe(false);
  expect(await isFolded([launch], true)).toBe(true);
  expect(await isFolded([call("Read"), launch])).toBe(true);
  expect(await isFolded([call("ToolSearch")])).toBe(true);
});

test("a call that has not run yet claims neither success nor a desktop", async ($, on) => {
  engine(on, []);
  const dot = async (props: object) => {
    const ui = await $.ui.mount({
      plugin: "poltergeist",
      component: "ToolUse",
      requestId: "t1",
      surface: "terminal",
      props: {
        tool_use_id: "t1",
        tool: `${PREFIX}session_open`,
        input: {},
        isRunning: false,
        isErrored: false,
        isInterrupted: false,
        ...props,
      },
    });
    const color = (await ui.find({ type: "Text", text: /●/ }))?.props.color;
    const claim = await ui.find({ type: "Text", text: /headless|desktop/ });
    await ui.unmount();
    return [color, claim === undefined];
  };
  expect(await dot({})).toEqual(["inactive", true]);
  expect(await dot({ input: { mode: "live" }, output: "live-1" })).toEqual([
    "success",
    false,
  ]);
});

test("setup runs without a model turn", async ($, on) => {
  engine(on, []);
  let argv: readonly string[] = [];
  on("process.run", (_, e) => {
    argv = e.argv;
    return {
      value: {
        exitCode: 0,
        stdout: "built\n",
        stderr: "",
        isStdoutTruncated: false,
        isStderrTruncated: false,
      },
    };
  });
  const answer = await $.command.run({
    command: "poltergeist:setup",
    args: "live",
    origin: { kind: "composer" },
    presentation: { isFullscreen: false, columns: 80 },
  });
  expect(argv[0]).toMatch(/tools\/setup$/);
  expect(argv[1]).toBe("live");
  expect(answer.text).toMatch(/built\nReconnect/);
});

test("a replay runs without a model turn", async ($, on) => {
  engine(on, []);
  let argv: readonly string[] = [];
  on("process.run", (_, e) => {
    argv = e.argv;
    return {
      value: {
        exitCode: 1,
        stdout: "1/2 launch\n",
        stderr: "step 2 failed\n",
        isStdoutTruncated: false,
        isStderrTruncated: false,
      },
    };
  });
  const answer = await $.command.run({
    command: "poltergeist:replay",
    args: "calc sum='1 + 1'",
    origin: { kind: "composer" },
    presentation: { isFullscreen: false, columns: 80 },
  });
  expect(argv[0]).toMatch(/tools\/serve$/);
  expect(argv.slice(1)).toEqual(["replay", "calc", "-v", "sum=1 + 1"]);
  expect(answer.text).toBe("1/2 launch\nstep 2 failed");
});

test("hints once at a server of another version", async ($, on) => {
  const seen = engine(on, []);
  on("process.run", () => ({
    value: {
      exitCode: 0,
      stdout: "The Poltergeist server is 1\n",
      stderr: "",
      isStdoutTruncated: false,
      isStderrTruncated: false,
    },
  }));
  await $.tool.call({ tool: `${PREFIX}session_open` });
  await until(() => seen.toasts.includes("The Poltergeist server is 1"));
  await $.tool.call({ tool: `${PREFIX}session_open` });
  await settle();
  expect(
    seen.toasts.filter((text) => text.startsWith("The Poltergeist")).length,
  ).toBe(1);
});
