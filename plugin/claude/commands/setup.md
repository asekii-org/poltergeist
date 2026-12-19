---
name: setup
description: Build the poltergeist server; with `live`, also allow screenshots of the running desktop
argument-hint: "[live]"
disable-model-invocation: true
---
Run this in the shell with a timeout of 10 minutes and show its output. Pass `live` only when the argument below is `live`: it registers the server with KWin, which then lets the server take screenshots of the user's desktop.

```sh
"${CLAUDE_PLUGIN_ROOT}/tools/setup" [live]
```

Argument: $ARGUMENTS

When it worked, tell the user to reconnect the server with `/mcp`.
