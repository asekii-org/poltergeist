// The live view: a widget above the editor that shows the open session, fed by
// `poltergeist-mcp watch`, a child that streams a line of JSON whenever a session
// changes. The counterpart of the pane in ../../claude/hooks/register.tsx.

import { type ChildProcess, spawn } from "node:child_process";
import { createInterface } from "node:readline";
import type { ExtensionContext, Theme } from "@earendil-works/pi-coding-agent";
import {
  allocateImageId,
  type Component,
  Image,
  type TUI,
  truncateToWidth,
} from "@earendil-works/pi-tui";
import type { Overview } from "../../claude/types/index.d.ts";

const WIDGET = "poltergeist";
// The picture takes at most this share of the terminal's height, and this many rows.
const HEIGHT_SHARE = 0.4;
const MAX_ROWS = 24;

type Frame = Overview & { png: string | null };

class View implements Component {
  // One id, so that a new picture replaces the last one in the terminal.
  private readonly imageId = allocateImageId();
  private image:
    | { revision: string; rows: number; component: Image }
    | undefined;

  constructor(
    private readonly tui: TUI,
    private readonly theme: Theme,
    private readonly frame: () => Frame,
  ) {}

  invalidate(): void {
    this.image = undefined;
  }

  render(width: number): string[] {
    const { sessions, session: shown } = this.frame();
    const session = sessions.find((one) => one.id === shown);
    if (session === undefined) return [];
    const { theme } = this;
    const others = sessions
      .filter((one) => one !== session)
      .map((one) => one.id);
    const title = session.isLive
      ? theme.fg("warning", "your desktop, as the agent saw it last")
      : theme.fg("dim", `${session.id} · ${session.width}×${session.height}`);
    const hint =
      others.length > 0
        ? `/poltergeist:view ${others[0]}`
        : "/poltergeist:view hides";
    return [
      `${title}${theme.fg("dim", ` · ${hint}`)}`,
      ...this.picture(width),
      ...session.windows.map((window) => {
        const text = window.title || "(untitled window)";
        return window.isFocused ? `▸ ${text}` : theme.fg("dim", `  ${text}`);
      }),
      ...session.programs.map((program) =>
        theme.fg("dim", `  ${program.command} — ${program.state}`),
      ),
    ].map((line) =>
      line.includes("\x1b_G") || line.includes("\x1b]1337")
        ? line
        : truncateToWidth(line, width),
    );
  }

  private picture(width: number): readonly string[] {
    const { png, revision } = this.frame();
    if (png === null || revision === null)
      return [this.theme.fg("dim", "No picture yet.")];
    const rows = Math.max(
      4,
      Math.min(MAX_ROWS, Math.floor(this.tui.terminal.rows * HEIGHT_SHARE)),
    );
    if (this.image?.revision !== revision || this.image.rows !== rows) {
      const component = new Image(
        png,
        "image/png",
        {
          fallbackColor: () =>
            this.theme.fg("dim", "This terminal shows no pictures."),
        },
        { maxWidthCells: width, maxHeightCells: rows, imageId: this.imageId },
      );
      this.image = { revision, rows, component };
    }
    return this.image.component.render(width);
  }
}

export class LiveView {
  private child: ChildProcess | undefined;
  private frame: Frame | undefined;
  private redraw: (() => void) | undefined;

  // *serve* starts the server's executable, *socket* is where the server streams.
  constructor(
    private readonly serve: string,
    private readonly socket: string,
  ) {}

  get isOpen(): boolean {
    return this.child !== undefined;
  }

  // The ids of the sessions as last seen.
  get sessions(): string[] {
    return this.frame?.sessions.map((session) => session.id) ?? [];
  }

  // The id of the session shown, undefined for none.
  get shown(): string | undefined {
    return this.frame?.session ?? undefined;
  }

  // Follows *session*, the newest when undefined, until it is closed or no session is
  // left; *onEnd* then hears why when nothing was ever shown.
  open(
    ctx: ExtensionContext,
    session?: string,
    onEnd?: (reason: string) => void,
  ): void {
    this.close(ctx);
    const args = [
      "watch",
      this.socket,
      ...(session === undefined ? [] : [session]),
    ];
    const child = spawn(this.serve, args, {
      stdio: ["ignore", "pipe", "pipe"],
    });
    this.child = child;
    let error = "";
    let hasShown = false;
    child.stderr.on("data", (data) => (error += String(data)));
    const end = (reason: string) => {
      if (this.child !== child) return;
      this.close(ctx);
      if (!hasShown) onEnd?.(reason);
    };
    child.on("error", (cause) => end(cause.message));
    child.on("close", () => end(error.trim() || "The server ended."));
    createInterface({ input: child.stdout }).on("line", (line) => {
      if (this.child !== child) return;
      const frame = JSON.parse(line) as Frame;
      if (frame.sessions.length === 0) {
        end("No session is open.");
        return;
      }
      this.frame = frame;
      if (!hasShown) {
        hasShown = true;
        ctx.ui.setWidget(WIDGET, (tui, theme) => {
          this.redraw = () => tui.requestRender();
          return new View(tui, theme, () => this.frame ?? frame);
        });
      }
      this.redraw?.();
    });
  }

  close(ctx: ExtensionContext): void {
    const { child } = this;
    this.child = undefined;
    this.frame = undefined;
    this.redraw = undefined;
    if (child === undefined) return;
    child.kill();
    ctx.ui.setWidget(WIDGET, undefined);
  }
}
