---
name: record
description: Do a task and save it as a macro that /poltergeist:replay repeats without a model
argument-hint: "NAME TASK"
disable-model-invocation: true
---
Do the task below with the poltergeist tools and save it as a macro. The first word is the macro's name, the rest the task: $ARGUMENTS

1. Call `session_open`, then `record_start` before you launch anything.
2. Do the task. Prefer `on` with a control's name over positions, and `wait` over `sleep`: a replay does not look at the screen.
3. End with a `wait` that proves the result: a `control`, a field with `holds`, the `clipboard`, a printed `log`, or `exited`. Without one the macro only repeats the clicks.
4. Call `record_save` with a one-line `description`. Leave out detours with `drop`. Pass texts that may differ next time as `values`.
5. Close the session, then call `replay` once to check the macro, and close that session too. When it fails, say at which step; do not call the macro done.

Answer with the macro's name, its file, the values it takes, and what it checks.
