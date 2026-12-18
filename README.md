# auto-rename

A Claude Code plugin that keeps your session's name in step with your work.
Every few turns, Haiku reads the conversation and renames the session, the
same way `/rename` does. The name shows in `/resume`, the terminal title and
anything else that reads Claude Code's session name.

Why: Claude Code stops naming a session once it has a custom name, and
`/clear` carries the old name into the new conversation, so a cleared session
keeps describing work you finished long ago. This plugin fixes that.

## Install

```
/plugin marketplace add nicoloboschi/claude-code-rename
/plugin install auto-rename@auto-rename
```

Restart Claude Code after installing.

## How it works

- When a turn ends (`Stop` hook, run in the background with `async`), it counts
  the turn. After the first turn and every 5th after that, it asks Haiku for a
  3–6 word name. Nothing waits on the model.
- When you send your next prompt (`UserPromptSubmit` hook), it applies the new
  name through the hook's `sessionTitle` output: that is the only moment
  Claude Code takes a name from a hook.
- So the name doesn't wait for you, it is also appended to the session's
  transcript as the same row `/rename` writes, the moment it is ready. Apps
  and `/resume` that read the transcript show it at once. Turn this off with
  `CLAUDE_RENAME_WRITE_TRANSCRIPT=0`.
- Haiku sees only message text (no tool calls, tool output or transcript
  metadata): your first few requests, which say what the session is about,
  the newest messages, and the current name. It keeps that name unless the
  session's main subject has changed, so names don't chase every subtask. A rename is about 5k input
  tokens, mostly cached, roughly $0.0005.
- Every rename is logged to `log` in the plugin's data folder
  (`~/.claude/plugins/data/auto-rename-auto-rename/`): time, seconds, bytes
  sent, tokens, cost and the name.
- Headless runs (`claude -p`, scheduled jobs) are skipped: nobody sees their
  name.
- **Your own names win.** If you `/rename` a session (or an app renames it for
  you) while the plugin is running, it leaves that session alone from then on.
  A name the session already had when the plugin first saw it (an older one,
  or one `/clear` carried over) is replaced.

## Settings

Environment variables, read when the hooks run:

| variable | default | meaning |
|---|---|---|
| `CLAUDE_RENAME_EVERY` | `5` | rename after the first turn and every N turns |
| `CLAUDE_RENAME_MODEL` | `haiku` | model used to pick the name |
| `CLAUDE_RENAME_WRITE_TRANSCRIPT` | `1` | `0`: don't append the name row to the transcript |

## Requirements and cost

- Nothing beyond Claude Code itself: the hooks are plain POSIX `sh` and call
  the `claude` CLI. Works anywhere Claude Code runs hooks (macOS, Linux,
  Windows through Git Bash).
- Each rename is one short `claude -p` call to Haiku, billed like any other
  Claude Code usage. It runs with no tools, no MCP servers, no hooks and no
  saved session.

## Files

- `hooks/hooks.json`: the two hooks.
- `scripts/rename.sh`: everything else, in one file.
- State (turn counts, the last name it gave) lives in the plugin's data folder.

## Test

```
sh test/rename.test.sh
```

## License

MIT
