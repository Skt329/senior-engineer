# 0006. Delegate work to OpenCode through a gated wrapper

Date: 2026-11-28
Status: accepted

## Context
The Claude Team plan does not last the user's whole week. The user also has an Anthropic API key, which they use with OpenCode, an open source coding agent. Both tools can run the same models (Sonnet 5.5 by default), so the difference between them is the harness: Claude Code has artifacts, claude.ai connectors, desktop app tools, and hooks; OpenCode has an equivalent coding toolset, custom agents, permission rules, and hard-deny policies. Work done in OpenCode is paid per token, while Claude plan usage is prepaid.

The user wants Claude Code to hand work to OpenCode and check the results, with OpenCode used only when the user permits it, and wants to be able to continue the same work in either tool.

## Options considered
- Manual only: the user runs OpenCode from the plan by hand.
- Claude Code runs OpenCode through a wrapper script, behind a hook and a mode switch, and checks every result.
- Turn delegation on automatically when weekly usage passes 50%.
- Drive a persistent OpenCode server over its HTTP API.

## Decision
Claude Code starts OpenCode only through `opencode/Invoke-OpenCodeTask.ps1`, with one of two plugin agents: `se-worker` (writes code) or `se-reader` (read-only). A PreToolUse hook gates every run on a mode the user sets with `/opencode-mode`: `ask` (the default) asks before each run, `on` skips the prompt for a set number of hours, and `off` blocks runs. The wrapper never passes `--auto`, so OpenCode's own `ask` rules are rejected in headless runs while they keep asking in the user's interactive sessions. Rules that must never break go in OpenCode `policies`, which a spike showed override agent rules.

Tasks are routed by harness capability and cost, not difficulty. Claude Code keeps decisions, Claude-only tools, and the final check. It delegates when the user asks, when weekly usage is 50% or more or running ahead of the week, when the 5-hour window is at 80% or more, or when a parallel worker saves time.

The two tools share state through files, not transcripts: `AGENTS.md`, the plan and its progress file (with a new `## Now` handoff block), and `git diff`.

## Consequences
- Good: Claude plan usage goes to conversation, decisions, and review, and the bulk of tool calls run on the API key. The user sees every run in the OpenCode app and can continue it there.
- Good: one source for rules and skills, since the installer generates OpenCode's `AGENTS.md` from `context/core-rules.md` and points OpenCode at the plugin's skills.
- Bad: API spend is real money. Each session carries about 16,500 tokens of fixed context, and the summary shows the cost of every run so it stays visible.
- Bad: the installer edits the user's global OpenCode config. It writes a backup first and touches only the text between its markers.
- Follow-ups: parallel workers in git worktrees, a status line cache so CLI sessions can read weekly usage, and a review of the shell allowlists after a few weeks of use.
