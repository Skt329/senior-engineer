---
name: opencode-delegation
description: This skill should be used before starting any coding, research, review, or log task to decide whether Claude Code does it or hands it to OpenCode, and whenever the user mentions OpenCode, delegation, their API key, usage limits, or running low on weekly usage. It covers routing by harness capability and plan usage, the se-worker and se-reader agents, model choice, writing a brief, running opencode/Invoke-OpenCodeTask.ps1, reading its summary, checking the result, and handing work between Claude Code and OpenCode in both directions.
---

# OpenCode delegation

OpenCode is a second coding agent on this machine. It runs the same Claude models through a different harness and bills the user's Anthropic API key, while Claude Code runs on the user's prepaid plan. Treat OpenCode as a capable peer for coding, research, and review, not as a junior. What differs is the tooling around the model and who pays.

## Who does what

| Work | Where |
|---|---|
| Talking with the user, clarifying questions, decisions, decision briefs, plans | Claude Code |
| Artifacts (documents, designs, sheets, decks), claude.ai connectors such as Figma, Slack, or the GitHub connector, desktop app tools (usage, sessions, browser pane, scheduled tasks) | Claude Code only |
| Checking every delegated result before it reaches the user | Claude Code |
| Implementing plan slices, tests, refactors, bug fixes with a known cause, docs in the repository | Either: se-worker |
| Searching and mapping the code, reviewing a diff, reading logs through gcloud, gh, or docker | Either: se-reader |

## Decide for each task

1. Does it need a Claude Code only capability from the table, or a conversation with the user? Then do it here.
2. Check the mode with the gate in mind: `off` means never delegate. `ask` means each run asks the user. `on` means the user wants delegation for now, so prefer it.
3. Read plan usage with the desktop app's usage tool (`get_usage`). Note the weekly percentage, the 5-hour percentage, and how far into the week it is (the weekly window resets every 7 days, so elapsed share = 1 - time to reset / 7 days).
4. Delegate when any of these holds:
   - the user asked for it;
   - weekly usage is 50% or more;
   - weekly usage is more than 15 points ahead of the elapsed share of the week (for example 45% used on day 3, which is 43% of the week, does not count; 60% used on day 3 does);
   - the 5-hour window is 80% or more;
   - a second worker in parallel saves real time while you do something else.
5. Otherwise do the work here: the plan is prepaid and the API is not.

When usage cannot be read (a CLI session, or the tool reports `unavailable`), ask the user once per session whether to delegate, unless the mode is `on`.

Before the first run in a session, say in one line what you will delegate, to which agent and model, and why.

## Agents and models

| Agent | Use for | Can edit | Shell |
|---|---|---|---|
| `se-worker` | Implementing a brief: code, tests, docs | Yes, inside the repository | Anything not denied; rules that would ask are rejected in headless runs |
| `se-reader` | Research, code maps, reviews, log reading | No | Read-only allowlist (git inspection, gh view and list, gcloud list, describe, logging read, docker ps, logs, inspect) |

Both agents never ask questions (a headless run cannot answer them), stop with `STATUS: blocked` instead of guessing, and end with a fixed report.

Models: leave `-Model` empty for the default, `anthropic/claude-sonnet-5-5`. Pass `anthropic/claude-haiku-5-5` for read-only lookups and summaries where speed matters more than depth. Add `#high` to a model for harder reasoning. Opus runs only when the user asks, and the gate blocks it unless `SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS=1`.

## Write the brief

OpenCode starts with no memory of this conversation. The brief is everything it knows about the task, so write it to a file in your scratchpad with the template in references/brief-template.md. A good brief names:
- the goal in one or two sentences;
- the files to read first, and the plan and progress file if there is one ("execute slice 3 of docs/plans/X.md only");
- exact scope: files it may change, and what is out of scope;
- decisions already made, so it does not reopen them;
- verification commands and the result to expect;
- anything it must not do in this repository beyond the agent's own limits.

## Run it

The wrapper lives two folders above this skill's base directory: `<plugin root>/opencode/Invoke-OpenCodeTask.ps1`. Run it in the background (the Bash or PowerShell tool with `run_in_background: true`) from the repository root:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<plugin root>/opencode/Invoke-OpenCodeTask.ps1" -Brief "<brief file>" -Title "<short title>" [-Agent se-reader] [-Model anthropic/claude-haiku-5-5] [-Session <id>] [-TimeoutMinutes 30]
```

- Never call `opencode run` directly and never pass `--auto`; the gate denies both.
- Only one se-worker runs per repository at a time (the wrapper holds a lock). se-reader runs can overlap, at most three at once.
- While a worker runs, do not edit the files in its scope. Other work is fine.
- Wait for the completion notification. Do not poll.

Exit codes: 0 done, 1 blocked, partial, unreported, or failed, 2 timeout, 3 delegation is off, 4 OpenCode not installed, 5 another worker holds the lock, 6 bad arguments.

## Read the result

Read only the wrapper's printed summary. Open `events.jsonl` in the run folder only to debug a failure.

- `done`: run the CHECKS commands yourself. They are cheap and prove the result. Read `git diff` for the files listed. Below 80% weekly usage, review the diff yourself. At 80% or more, send it to se-reader with a review brief and read its findings. Fix small problems directly, or send a follow-up to the same session with `-Session <id>`, which keeps the worker's context and is cheaper than a new brief.
- `blocked` or `partial`: read BLOCKED and NOTES. Rewrite the brief, do the rest here, or ask the user, for example to add a dependency. Never loosen OpenCode's permissions or policies to get past a block without the user.
- `failed`, `timeout`, or `unreported`: read the stderr lines in the summary, fix the cause, and retry once at most. After a second failure, stop and tell the user (loop breaker).

Then hand over as usual: what changed, the commit block, and the run's cost from the summary. Mention the total cost when a batch of runs finishes.

## Handing work between the two tools

State lives in files, not transcripts. Both tools read `AGENTS.md`, the plan, its progress file, and `git diff`.

- Keep the progress file's `## Now` block current at every handoff: who holds the work, what is done, the exact next step, open questions.
- Every delegated session appears in the OpenCode app under its title (`claude: <title>`). The user can open it there and keep working.
- When the user continues in OpenCode on their own, they paste the planning skill's handoff prompt. When they come back, start from the progress file's Now block, `git status`, and `git diff`. If you need to see what an OpenCode session did, `opencode session list --format json` and `opencode session export <id> --sanitize` are read-only and pass the gate.

## Shared workspace knowledge

Put facts that both tools need (gcloud project IDs and configurations, log queries, docker compose services, the local database, CI) in the repository's `AGENTS.md`, using references/workspace-facts.md. Claude Code reads `AGENTS.md` when the repository has no `CLAUDE.md`. If a `CLAUDE.md` is needed for Claude-only notes, make its first line `@AGENTS.md`. Claude Code's auto memory is invisible to OpenCode, so when a remembered fact matters to both, suggest moving it to `AGENTS.md`.

## Setup and modes

The user installs the OpenCode side once with `opencode/Install-OpenCodeConfig.ps1`, and again after plugin updates. If the wrapper exits with code 4, or OpenCode reports an unknown agent, ask the user to run it. opencode/README.md explains the setup.

The user controls delegation with `/opencode-mode off | ask | on [hours] | status`. Do not run the mode switch or the installer unless the user asked; the gate asks the user for both.
