# Changelog

All notable changes to this plugin are recorded here. The format follows Keep a Changelog, and versions follow Semantic Versioning.

## [Unreleased]

### Added
- Optional delegation to OpenCode, which runs the same Claude models on your Anthropic API key, so the Claude plan lasts longer. Claude Code starts runs only through `opencode/Invoke-OpenCodeTask.ps1`, which never passes `--auto`, allows one writer per repository, and prints a summary of about 40 lines with the run's cost.
- Two OpenCode agents: `se-worker`, which executes one brief and ends with a fixed report, and `se-reader`, which is read-only with a shell allowlist for git, gh, gcloud, and docker inspection.
- OpenCode policies that hard-deny git history writes, secret files, token printing, privilege elevation, and irreversible cloud and repository deletes in every OpenCode session.
- `opencode/Install-OpenCodeConfig.ps1`, which installs the agents, generates OpenCode's `AGENTS.md` from the plugin's rules, writes the policies and the skills path between markers in the global OpenCode config, and backs up everything it touches.
- The `/opencode-mode` command (off, ask before each run, or on for a number of hours) and an OpenCode gate hook that enforces it, allows only the two agents and approved models, and blocks raw `opencode run` and `--auto`, using the shell guard's parser so nested shells and `Start-Process` are followed. The file guard asks before edits to the mode file.
- The opencode-delegation skill: routing by harness capability and plan usage, brief templates, how to read and verify a run, handoff in both directions, and a workspace facts template for `AGENTS.md`.
- A `## Now` handoff block in the progress file template, so Claude Code and OpenCode can pick up each other's work.
- Tests for the OpenCode helpers and the gate, on Windows PowerShell 5.1 and PowerShell 7.

## [0.1.0] - 2026-10-02

### Added
- Standing rules injected at session start and again after /clear and compaction, plus short rules for every subagent.
- Shell guard for the Bash and PowerShell tools. It blocks history-changing git commands and asks before git stash, recursive deletes, dependency changes, deploys, infrastructure changes, and database migrations, including when the command is wrapped in another shell (bash -c, cmd /c or //c, powershell -Command) or a wrapper word such as sudo or env.
- File guard that blocks reading secret files and asks before edits to environment files and CI configuration.
- Agent gate that asks before every subagent spawn and blocks the built-in Explore agent, fork subagents, and Opus subagents unless they are turned back on.
- Three agents: scout on Haiku, implementer on Sonnet, and reviewer on Sonnet.
- Twelve skills: planning, delegation, git-workflow, engineering-standards, system-design, decision-brief, testing, debugging, code-review, deployment, documentation, and ui-design.
- The humanize-writing skill, bundled unchanged.
- An automated test runner for the hooks and the plugin structure, and a manual test script.
- Installation straight from GitHub with `/plugin marketplace add Skt329/senior-engineer`.
- The MIT License, with `skills/humanize-writing/` under CC BY-SA 4.0.
- A contributing guide, issue forms, a pull request template, and a CI workflow that runs the tests on Windows PowerShell 5.1 and PowerShell 7.
