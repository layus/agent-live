# agent-live

Watch, live and unabridged, everything a Claude Code agent's Bash commands
print, while the agent itself keeps seeing only what it asked for (RTK
summaries, `| tail -20`, `> build.log; tail -5 build.log`, ...).

```sh
agent-live-follow          # in another terminal: the live stream
agent-live-follow -n 200   # same, with the last 200 lines first
```

Logs live in `~/.local/state/agent-live/` (`$AGENT_LIVE_DIR`):
`all.log` is the combined stream (rotated at 50 MB), `<id>.log` one file per
command (kept 7 days).

## How it works

`hook` is a Claude Code `PreToolUse` hook for the Bash tool. It replaces
`rtk hook claude`: it runs RTK's hook first, keeps its rewrite, then rewrites
the command again so that output that would be hidden gets copied to the log:

| Agent writes | Rewritten to | Log gets |
|---|---|---|
| anything | `{ cmd } > >(__al_tee) 2> >(__al_tee >&2)` | everything printed |
| `cmd \| tail -20` (also `head`, `grep`, `sed`, `awk`, `wc`, `jq`...) | `cmd \| __al_cap \| tail -20` | the full stream before the filters |
| `cmd > F 2>&1` (also `>>`, `&>`, `>/dev/null`) | `cmd > >(__al_to F) 2>&1` | text copy of what goes to F (≤ 10 MB) |
| `rtk grep ...` | `rtk` is a shell function putting `shims/` first on PATH | raw output of the programs RTK runs |
| `$(cmd \| grep x)` | `$(cmd \| __al_cap \| grep x)` | the full stream |

The agent's own command stays visible inside the rewrite (so permission
checks still review what actually runs); the helpers live in `prelude.zsh`,
which the rewritten command sources. Each command's block in the log ends with
`└─ exit=N · 12.3s`, or `└─ interrupted` if the shell was killed (a small
`setsid` watchdog notices). Commands that only re-read Claude's background-task
output are logged as one `↺` line.

Commands are parsed with [shfmt](https://github.com/mvdan/sh)'s parser
(`shfmt --to-json`, bash dialect); the hook only inserts or replaces text at
the byte offsets it reports. Commands shfmt can't parse (zsh-only syntax) are
left as they are, and only the outer wrapper logs them. Exit codes, `cd`,
variables and the agent's view are unchanged.

## Files

- `hook` — the PreToolUse hook (Python 3; needs `shfmt` on PATH; calls `rtk hook claude` if RTK is installed).
- `prelude.zsh` — helpers sourced by every rewritten command (zsh).
- `shim` — wrapper that logs the raw output of a program RTK runs; the hook
  links it as `~/.local/state/agent-live/shims/<program>` on demand.
- `follow` — `tail -F` on `all.log` (installed as `agent-live-follow`).
- `tests/run-one '<cmd>'` — show the agent view, exit code and log for one command.
- `tests/regress` — the agent view must be identical with and without the hook
  (needs `shfmt` on PATH: `nix shell nixpkgs#shfmt -c tests/regress`).

## Install

With Nix, package `hook`, `prelude.zsh` and `shim` together and wrap `hook`
with `shfmt` on its PATH; this provides `agent-live-hook` and
`agent-live-follow`. Then, in `~/.claude/settings.json` (or a project's
`.claude/settings.local.json`), use it instead of `rtk hook claude`:

```json
{ "hooks": { "PreToolUse": [ { "matcher": "Bash",
    "hooks": [ { "type": "command", "command": "agent-live-hook" } ] } ] } }
```

From a checkout, point the hook command at `<checkout>/hook` instead (needs
`python3` and `shfmt` on PATH).

Kill switch: `touch ~/.local/state/agent-live/disabled` (falls back to plain RTK).

Commands that mention the log folder are not wrapped (logging them would
append to the file they read). As a backstop, if one command's log passes
`$AGENT_LIVE_MAX_LOG` bytes (default 1 GB), its watchdog empties that log and
`all.log`, which also ends such a read loop.

## Known limits

- stdout and stderr go through separate `tee`s, so their relative order can
  change slightly, for the agent and in the log.
- Not captured: files a program writes itself (`curl -o`, `--log-file`), and
  rewrites in commands using zsh-only syntax (shfmt parses bash).
- `rtk ls` runs `ls` twice, so the log shows two raw blocks.
- Requires zsh as the shell Claude Code runs commands in.
