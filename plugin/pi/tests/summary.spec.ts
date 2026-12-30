import { expect, test } from "bun:test";
import { replayArguments } from "../../shared/replay.ts";
import { summary } from "../../shared/summary.ts";

test("tells what a pointer step points at", () => {
  const steps = [
    { action: "click", on: "menu item Save" },
    { action: "click", x: 5, y: 6 },
    { action: "move", on: "Volume" },
    { action: "wheel", on: "List", dy: 3 },
    { action: "wheel", dy: 1 },
  ];
  expect(summary("input", { window: "kwrite", steps })).toBe(
    'kwrite · click "menu item Save" · click 5,6 · move "Volume" · wheel 0,3 on "List" · wheel 0,1',
  );
});

test("names the window and filter of controls", () => {
  expect(summary("controls", { window: "kwrite", filter: "save" })).toBe(
    'kwrite · "save"',
  );
  expect(summary("controls", {})).toBe("");
});

test("a replay takes values and options as people type them", () => {
  expect(replayArguments("calc sum=1+1 city='New York' --visible")).toEqual([
    "replay",
    "calc",
    "-v",
    "sum=1+1",
    "-v",
    "city=New York",
    "--visible",
  ]);
  expect(replayArguments('./a=b.yml "x y" empty=')).toEqual([
    "replay",
    "./a=b.yml",
    "x y",
    "-v",
    "empty=",
  ]);
  expect(replayArguments("task --live")).toEqual([
    "replay",
    "task",
    "--live",
    "--yes",
  ]);
});
