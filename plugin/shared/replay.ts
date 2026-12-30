// The command line of `/poltergeist:replay NAME [VALUE=TEXT]... [--live] [--visible]`
// for `poltergeist-mcp replay`.

// Splits *line* at spaces outside of quotes, which it takes off.
function words(line: string): string[] {
  const found: string[] = [];
  let word: string | undefined;
  let quote = "";
  for (const character of line) {
    if (quote !== "") {
      if (character === quote) quote = "";
      else word += character;
    } else if (character === '"' || character === "'") {
      quote = character;
      word ??= "";
    } else if (/\s/.test(character)) {
      if (word !== undefined) found.push(word);
      word = undefined;
    } else word = (word ?? "") + character;
  }
  if (word !== undefined) found.push(word);
  return found;
}

// Returns the arguments for the server. The person typed the command, so
// `--live` needs no second question.
export function replayArguments(line: string): string[] {
  const args = words(line).flatMap((word) =>
    /^[A-Za-z_]\w*=/.test(word) ? ["-v", word] : [word],
  );
  return ["replay", ...args, ...(args.includes("--live") ? ["--yes"] : [])];
}
