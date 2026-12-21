---
name: lxit
description: Write and run lxit tasks (lute task runner binary, ernisto/lxit) — tasks (lxit.task) in tasks.luau, jobs, lxit.run/lxit.depends/lxit.outputs/lxit.fetch/lxit.watch, typed bins via lxit.bin, caching, dry-run, tool resolution. Use when editing tasks.luau or bin types.
---

# lxit

Task runner on lute, shipped as a compiled binary (`lxit = "ernisto/lxit@<version>"` in rokit/aftman). Tasks (`lxit.task(fn)`) are returned in a table from `tasks.luau` in the working directory.

## CLI

`lxit [-f|--force] [--dry-run] [--deep] [-y|--yes] <command> <task> [args]` — commands: `run` (once), `watch` (rerun on change to any depends path seen).

- No command → help, in order: commands, options, env vars (every var any task reads, with status), tasks + args parsed from `tasks.luau` (call style: `lint(place?, branch?)`, `?` = optional; under it one `- branch: dev | prod` (choices dim) line per literal-union param, direct or via a type alias).
- `--force` reruns everything. `--dry-run` runs no command/fetch/call, treats missing depends as stale, `watch` runs once. `--deep` shows children of fresh tasks. `--yes` auto-installs missing tools (needed for CI / non-console stdin).
- Env from `.env` merged over process env, frozen; read via `lxit.env.*` (below). Commands inherit it.
- Task description = the `--` comment block right above its `local function` (no blank line between), then `(needs env: …)`.
- Task list also shows env vars each task reads (`NAME?` = has default), found statically through the task's body and every local fn it references: dim = set, yellow = unset but has a default, red = unset and required.

## API

`tasks.luau` and every module it requires by relative / `@self` / config alias path run with the `lxit` global (lxit loads them itself: no require cycles; aliases come from `.luaurc` / `.config.luau` via `@std/luau.resolveConfig`, relative ones from the project root; `@std/*`, `@lute/*` and aliases to non-files go to lute); alias fns as locals: `task`, `run`, `depends`, `outputs`, `fetch`, `watch`, `env`. Types: `lxit.d.luau` release asset, e.g. luau-lsp `definitionFiles: { "lxit": "https://github.com/ernisto/lxit/releases/latest/download/lxit.d.luau" }`.

Everything runnable is a **job**, made by calling something and run by `lxit.run`:

- `lxit.task(fn)` → fn making task jobs: `local build = lxit.task(function(place: string?) ... end)`, `build('start')` is a job. The task's name keys freshness: `debug.info` name (`lxit.task(local_fn)`), else read off its source line `local <name> = lxit.task(function`. Make every fn a task that tasks call.
- `bin.sub.cmd(args, env?)` → command job (a step of the running task). Output is captured, never streamed; `run` returns an **exec** `{ ok, exitcode, stdout, stderr }`. Unless `exec:read()` (→ `stdout, stderr`, marks it read) is called before the task's next `run`/`depends`/`outputs` or its end, a failed exec prints `✗ label`, its exit code and its output, and fails the task; a successful unread one prints nothing. A task may return its exec: the caller then owns it. Fresh/dry steps return an empty ok exec. Read to post-process output (e.g. dedupe diagnostics) and print it yourself. `args` table: positional entries + `key = value` → `--key value` (`_`→`-`, 1-char → `-k`, `true` → bare flag, `false`/nil skipped, array → repeated flag); flags go before positionals.
- `lxit.fetch(url, path)` → download job (a step).
- `lxit.print(text)` → text under the current task (indented, secrets redacted), ordered with the call tree.
- `lxit.live(cmd_job)` → same command with inherited stdio (streams, captures nothing): for long-running servers/log tails (`rojo serve`). Its exec still fails the task when unread.
- `lxit.watch(job, ...)` → job rerunning the jobs forever on change to any depends path seen (dry run: once).
- `lxit.run(job, ...)` one job: returns its results; more: runs them in parallel, returns each one's first result in order, first failure rethrown after all finish. Same task + paths in two branches runs once.
- `lxit.env.string(name, default?)` / `lxit.env.number(...)` / `lxit.env.bool(...)` (`true|false|1|0|yes|no`) read env inside tasks; no default → required, missing/empty errors loud. Use the paren form `env.string('X', d)` for defaults so the task list sees it. `lxit.env.secret.string(name, default?)` reads like `string` but masks the value as `***` in everything lxit prints (call tree, errors, reported command output) — not `live` command stdio, so still pass secrets to commands as child env (3rd `lxit.run` arg), never as flags.
- `lxit.depends(...)` / `lxit.outputs(...)` declare the current task's inputs/outputs (`outputs` creates parent dirs). `depends` also takes task jobs: prerequisites run in parallel, everything they (and their children) output becomes an input, returns each job's first result: `local project = depends(place_project(p), 'src')`. `depends` takes globs too (`'places/**/*.luau'`, `'{client,server}/*.luau'`; `*`/`?` within a segment, `**` across): mtime is the newest match, watch mode only reacts to matching files (plus new dirs under the glob). Must be inside a task node.
- Order inside a task: `depends` (incl. prerequisite jobs), then `outputs`, then the work. `outputs` decides freshness: fresh (or dry run) → the rest of the task body is skipped and the task returns its outputs, so plain Luau work after `outputs` is cached too. Return the output path from such tasks so callers get it either way.
- Modules expose tasks that declare their own depends/outputs (e.g. a `rojo_build(args)` task doing `depends(args[1]) outputs(args.output) run(rojo.build(args))`); tasks run under a stale task rerun.

## Caching

Nothing is persisted. A task with outputs skips its remaining body at `outputs`; a task without them skips its steps (make-style) — when not `--force`, not under a stale task, all outputs exist, every output is at least as new as every depends path, and no child task with outputs reran. Within one process (watch, shared tasks) a rerun also needs unchanged command args. Tasks without outputs always run on a fresh invocation. A command that leaves its outputs untouched (e.g. `pesde install` with an unchanged lock) reruns until an output gets newer.

## Output

Call tree, printed as it happens (no buffering): per task, dim `· name(args)` when fresh or when nothing ran under it (fresh children and steps hidden unless `--deep`), else yellow `~ name(args)` as soon as a step under it starts. Steps: white `>` when a command starts (or would, in dry-run), dim `·` fresh; when it ends, green `✓ label`, or red `✗ label` + `exited with N`. A header waits until its task decides freshness (lines under it are held), so it is never drawn running by mistake. No closing lines. Command output is captured, never streamed into the tree (`live` output streams): an unread failed command prints its output when it is reported, under a dim `✗ label …` line unless its finish line is right above. Use `lxit.print(text)` (not `print`) for task output so it prints under its task. Parallel tasks interleave line by line, but each block (start, finish + output, text) prints whole, and a line not continuing the previous line's task gets the full task stack re-printed above it as coloured headers.

## Bins

Made in `tasks.luau`: `lxit.bin 'owner/repo[@version]' :: <type>`, with per-subcommand arg types (`lxit_cmd<{ flag: type? }>`, global type) — keep the types in a required module if long — add flags there for autocomplete. Indexing appends subcommands (`rojo.plugin.install`); dynamic subcommands typed as `{ [string]: cmd<...> }` indexers.

Resolved from rokit storage `~/.rokit/tool-storage/<owner>/<repo>/<version>` (no version = newest installed). Resolution is lazy (only when a step really runs), cached per run. Missing → prompt, one keypress: install from GitHub / abort, then any installed version (listed newest first, keys 1-9). The pick lasts for this run only.

## Gotchas

- Scripts used from tasks must export a function, not do work at top level (lute modules cannot yield at require time).
- Non-terminal stdin (CI, pipes) makes a missing tool an error → pass `--yes`.

Internals (module map, freshness mechanics, tool install, typing notes): `AGENTS.md` in ernisto/lxit.
