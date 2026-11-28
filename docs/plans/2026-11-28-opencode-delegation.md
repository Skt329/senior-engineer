# Plan: delegate work to OpenCode from Claude Code

Date: 2026-11-28
Branch: feature/opencode-delegation
Mode: major
Decision record: docs/decisions/0006-opencode-delegation.md

## Goal

Claude Code can hand coding, research, and review work to OpenCode, which runs on the user's Anthropic API key, so the Claude Team plan lasts the whole week. Claude Code keeps the conversation with the user, the decisions, the Claude-only tools (artifacts, claude.ai connectors, desktop app tools), and the final check of every result. The user can also open OpenCode directly and continue where Claude Code stopped, and the other way round.

Success means:
- Claude Code starts an OpenCode run with one command, gets back a summary of about 40 lines, and never reads the raw event stream unless something failed.
- No OpenCode run starts without the user's permission: every run asks, unless the user turned delegation on for a number of hours, and `off` blocks every run.
- A headless run can never commit, read secrets, or approve an `ask` rule. The user's own OpenCode sessions keep asking as before.
- Rules, skills, and project facts come from one place and load in both tools.

## Facts this plan rests on (checked 2026-11-28)

OpenCode is the desktop app, v2.4.2. Its CLI is `%LOCALAPPDATA%\Programs\ai.opencode.desktop\resources\opencode-cli.exe` and is not on PATH. A spike in a scratch repository with `anthropic/claude-haiku-5-5` showed:

| Question | Result |
|---|---|
| `run --format json` output | One JSON object per line. `type` is `step_start`, `text`, `tool_use`, or `step_finish`. `tool_use.part` has `tool`, `state.status` (`completed` or `error`), `state.input`, `state.output`, `state.error`. `step_finish.part` has `reason`, `cost`, and `tokens` (`input`, `output`, `reasoning`, `cache.read`, `cache.write`). Every event has `sessionID`. |
| A rule that resolves to `ask` in a headless run | Rejected at once, with the error "This non-interactive run cannot ask the user for permission". The run does not hang. stderr gets `! permission requested: ...; auto-rejecting`. |
| `--auto` | Approves every `ask`. The wrapper must never pass it. |
| A `policies` entry `tool.use` deny against an agent rule that allows `shell *` | The policy wins: "Blocked by configuration policy". |
| `--standalone` | Inherits the caller's environment variables, finds the saved Anthropic login, and writes sessions to the same database the desktop app reads. |
| Cost | About 16,500 tokens of fixed context per session (cached after the first call). Five Haiku runs cost $0.006. |

Other facts from the OpenCode docs: there is one global config file (`~/.config/opencode/opencode.json` or `.jsonc`) and no include mechanism; agents can live in `~/.config/opencode/agents/*.md` with their own permissions; the `skills` config array adds skill directories; `AGENTS.md` is read from the global config directory and from the workspace upward, with a `CLAUDE.md` fallback. Claude Code v2.1.277 and later reads `AGENTS.md` when there is no `CLAUDE.md`, and a `CLAUDE.md` can import it with `@AGENTS.md`.

## Design

### Who does what

Routing is by harness capability and by cost, not by how hard the task is. Both tools run the same models.

- Claude Code only: talking with the user, decisions and decision briefs, artifacts (documents, designs, sheets, decks), claude.ai connectors, desktop app tools (usage, sessions, browser pane), hooks, and the final verification of delegated work.
- Either tool: coding, tests, refactors, research in the repository, log reading through the CLI, writing docs in the repository, and code review.
- Claude's plan is prepaid and the API is not, so with spare plan capacity Claude Code does the work itself. Delegate when the user asks, when weekly usage is 50% or more, when weekly usage runs more than 15 points ahead of the share of the week that has passed, when the 5-hour window is at 80% or more, or when a second worker in parallel saves real time.

### Pieces

1. `opencode/agents/se-worker.md`: a primary agent that executes one brief from Claude Code exactly, never asks questions (headless runs cannot answer), stops with `STATUS: blocked` instead of guessing, and ends with a fixed report.
2. `opencode/agents/se-reader.md`: the same contract, read-only. Edits are denied and shell is an allowlist of read-only commands (git inspection, gh view and list, gcloud list, describe and logging read, docker ps, logs and inspect).
3. `opencode/config/policies.jsonc`: the hard layer. Git history writes, secret files, token printing, privilege elevation, and irreversible cloud deletes are denied for every agent, interactive or not.
4. `opencode/Install-OpenCodeConfig.ps1`: backs up and updates the user's OpenCode config. It copies the two agents (with the plugin's skills path filled in), generates `~/.config/opencode/AGENTS.md` from `context/core-rules.md` with four OpenCode wording changes, and writes the policies and the `skills` path between `// senior-engineer:begin` and `// senior-engineer:end` markers in the global config.
5. `opencode/Invoke-OpenCodeTask.ps1`: the only way Claude Code starts a run. It checks the mode and the model allowlist itself (the gate is not its only guard), takes a lock atomically so only one worker writes to a repository at a time, runs `opencode run --standalone --format json --agent <agent> --file <brief>`, never with `--auto`, with stdin, stdout, and stderr redirected to files so a process left behind cannot hang it, enforces a timeout, and prints a summary built from the events plus `git status`.
6. `opencode/Set-OpenCodeMode.ps1` and `commands/opencode-mode.md`: the `/opencode-mode off | ask | on [hours] | status` switch. The state lives in `~/.claude/senior-engineer/opencode-mode.json`. With no file, the mode is `ask`.
7. `hooks/scripts/opencode-gate.ps1`: a PreToolUse guard for Bash and PowerShell commands that mention OpenCode. Mode `off` denies wrapper runs, `ask` asks, and `on` (not expired) adds no prompt. It denies raw `opencode run` and `--auto`, denies models outside the allowlist (Sonnet 5.5 and Haiku 5.5 unless `SENIOR_ENGINEER_OPENCODE_MODELS` says otherwise, Opus only with `SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS=1`), and asks before the mode switch, the installer, and OpenCode commands that change its own config.
8. `skills/opencode-delegation`: the routing rules, the brief templates, the run and review procedure, handoff in both directions, and a workspace facts template for `AGENTS.md`.
9. A `## Now` block in the progress template so either tool can pick up a plan, plus a short rule in `context/core-rules.md`.

### Data shapes

Mode file (`opencode-mode.json`, UTF-8):

```json
{ "mode": "on", "until": "2026-11-28T21:00:00.0000000+05:30", "setAt": "2026-11-28T09:00:00.0000000+05:30" }
```

`mode` is `off`, `ask`, or `on`. `until` is set only for `on`. An `on` past `until` behaves as `ask`. `SENIOR_ENGINEER_STATE_DIR` overrides the directory (used by tests).

Run directory: `%LOCALAPPDATA%\senior-engineer\opencode-runs\<yyyyMMdd-HHmmss>-<slug>\` with `brief.md`, `events.jsonl`, `stderr.log`, `summary.md`, and `summary.json`.

Lock file: `<git dir>\senior-engineer-opencode.lock`, created with `FileMode.CreateNew`, holding `{ "pid", "pidStart", "childPid", "childStart", "title", "started" }`. The lock is alive while the wrapper or its OpenCode process runs, matched by process ID and start time so a reused ID does not count. A dead lock is replaced.

Worker report (last message of every se-worker run):

```
STATUS: done | partial | blocked
SUMMARY: two to four sentences
FILES: one path per line with (added), (changed), or (deleted)
CHECKS: one "command -> result" per line
BLOCKED: what was rejected or unclear, or none
NOTES: deviations, unrelated problems, follow-ups, or none
COMMIT: type(scope): subject | one-sentence body
```

Wrapper exit codes: 0 completed, 1 the run reported blocked, partial, or failed, 2 timeout, 3 delegation is off, 4 OpenCode CLI not found, 5 another worker holds the lock, 6 bad arguments.

## Slices

Each slice is one commit. Files belong to exactly one slice so the commit blocks can be run in order at the end.

### Slice 1: docs(plans): plan OpenCode delegation and record the decision

Files: `docs/plans/2026-11-28-opencode-delegation.md`, `docs/decisions/0006-opencode-delegation.md`.
Verify: both files exist and read cleanly.

### Slice 2: feat(opencode): add OpenCode agents, policies, installer, and run wrapper

Files: `opencode/agents/se-worker.md`, `opencode/agents/se-reader.md`, `opencode/config/policies.jsonc`, `opencode/lib/OpenCodeTools.psm1`, `opencode/Install-OpenCodeConfig.ps1`, `opencode/Invoke-OpenCodeTask.ps1`, `opencode/Set-OpenCodeMode.ps1`, `hooks/scripts/lib/OpenCodeState.psm1`, `tests/opencode.tests.ps1`, `tests/fixtures/opencode-run.jsonl`.

`OpenCodeTools.psm1` exports:
- `Resolve-OpenCodeCli` returns the CLI path from `OPENCODE_CLI`, then PATH (`opencode`, `opencode-cli`), then the desktop app path, or `$null`.
- `ConvertTo-OpenCodeRunSummary -Lines <string[]> -ExitCode <int> -TimedOut <bool>` returns an object with `Status`, `SessionId`, `Steps`, `ToolCounts`, `ToolErrors`, `Rejected` (tool, input, error), `FilesTouched`, `Commands`, `Tokens`, `Cost`, `FinalText`. Unknown event types are counted, never fatal. Lines that are not JSON are skipped.
- `Format-OpenCodeRunSummary` renders that object as Markdown of at most about 60 lines.
- `New-OpenCodeAgentsMd -CoreRules <string>` applies the four wording replacements and throws if an anchor is missing, so drift in `core-rules.md` fails the tests instead of shipping silently.
- `Set-MarkedBlock -Text <string> -Block <string>` inserts or replaces the text between the markers after the first `{`, and throws if `"policies"` or `"skills"` already appear outside the markers.

Tests in `tests/opencode.tests.ps1` (exit 0 when all pass): the fixture summarizes to status `done`, one rejected shell call, the policy-blocked call, files and commands listed, tokens and cost summed; the AGENTS.md generator applies all four replacements to the real `context/core-rules.md`; marker insertion is idempotent, keeps the rest of the file byte for byte, and refuses a duplicate key; the mode module round-trips `off`, `ask`, and `on` with an expiry, and treats an expired `on` as `ask`.

Verify: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\opencode.tests.ps1` and the same with `pwsh`. Expect `0 failed`.

### Slice 3: feat(opencode): gate OpenCode runs and add the delegation skill

Files: `hooks/scripts/opencode-gate.ps1`, `hooks/scripts/file-guard.ps1`, `hooks/hooks.json`, `commands/opencode-mode.md`, `tests/cases/opencode-gate.cases.json`, `tests/cases/file-guard.cases.json`, `tests/run-tests.ps1`, `skills/opencode-delegation/SKILL.md`, `skills/opencode-delegation/references/brief-template.md`, `skills/opencode-delegation/references/workspace-facts.md`.

`hooks.json` adds one `if` filter per shell tool for the gate, `Bash(*pen*ode*)` and `PowerShell(*pen*ode*)`, which match "opencode" and "OpenCode" whether or not filters are case-sensitive (two filters could start the gate twice). The gate parses commands with `ShellParser.psm1`, so it judges each program a command runs, follows `bash -c`, `cmd /c`, `powershell -Command`, `Start-Process`, and `npx`, and ignores commands that only mention OpenCode in text. The file guard asks before Edit or Write on `opencode-mode.json`. `run-tests.ps1` runs the gate cases with a temporary state directory, runs `tests/opencode.tests.ps1` as a child process, checks `opencode/` scripts for ASCII, clears the new environment variables for hook runs, and expects 14 skills.

Verify: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1` and `pwsh -File tests/run-tests.ps1`. Expect `0 failed`.

### Slice 4: feat(rules): route work to OpenCode and keep a handoff block in progress files

Files: `context/core-rules.md` (new section 15, file stays under 7,500 characters), `skills/planning/references/progress-template.md` (`## Now` block), `skills/planning/SKILL.md` (handoff works from OpenCode too).
Verify: the full test run again.

### Slice 5: docs(opencode): document setup, daily use, and manual tests

Files: `opencode/README.md`, `README.md`, `CHANGELOG.md`, `TESTING.md` (scenarios 20 to 23), `docs/plans/2026-11-28-opencode-delegation.progress.md`.
Verify: links resolve to files that exist.

## After the slices (outside the repository, with a backup)

1. Run `opencode\Install-OpenCodeConfig.ps1`. It moves the 13 copied skill folders in `~/.config/opencode/skills` to a dated backup folder, because the `skills` path now points at the plugin.
2. End-to-end check: start one real se-worker run through the wrapper with Sonnet 5.5 and read the summary.

## Risks

- `if` filters with a leading `*` are not covered by the automated tests. TESTING.md scenario 20 checks them by hand. The wrapper also refuses to run when the mode is `off`, so a filter that never fires still cannot bypass `off`.
- Shell patterns are best effort, as OpenCode's own docs say. The policies cover the irreversible cases, the headless `ask` rejection covers the risky ones, and credentials scoped by the user (a read-only gcloud configuration through `SENIOR_ENGINEER_OPENCODE_GCLOUD_CONFIG`, a read-only database role) are the real boundary.
- OpenCode v2 is young and its flags may change. The wrapper keeps every flag in one place.

## Out of scope

Parallel workers in separate git worktrees, a status line cache for weekly usage in the CLI, and converting transcripts between the two tools.
