// What `poltergeist-mcp watch` says about one open session.
export type SessionOutline = {
  id: string;
  isLive: boolean;
  width: number;
  height: number;
  programs: { command: string; state: string }[];
  windows: { title: string; isFocused: boolean }[];
};

// The sessions, and which one the picture of that revision shows.
export type Overview = {
  sessions: SessionOutline[];
  session: string | null;
  revision: string | null;
};

declare module "claude-code" {
  interface PluginState {
    poltergeist: { overview: Shaped<Overview> };
  }
}
