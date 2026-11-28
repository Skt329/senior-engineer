# Progress: delegate work to OpenCode from Claude Code

Plan: docs/plans/2026-11-28-opencode-delegation.md
Branch: feature/opencode-delegation
Last updated: 2026-11-28 by Claude Code

## Now
Holder: the user, since 2026-11-28
State: all five slices are built and tested in the working tree, and nothing is committed yet. The OpenCode config on this machine is installed from this branch.
Next: the user runs the five commit blocks below in order, then the manual scenarios 20 to 23 in TESTING.md.
Open questions: none

## Slices
- [~] 1. docs(plans): plan OpenCode delegation and record the decision
- [~] 2. feat(opencode): add OpenCode agents, policies, installer, and run wrapper
- [~] 3. feat(opencode): gate OpenCode runs and add the delegation skill
- [~] 4. feat(rules): route work to OpenCode and keep a handoff block in progress files
- [~] 5. docs(opencode): document setup, daily use, and manual tests

Markers: [ ] to do, [~] built and tested, waiting for the user's commit, [x] done and committed, [!] blocked (say why below)

## Log
- 2026-11-28: spike in a scratch repository with Haiku confirmed the JSON event shape, that headless `ask` rules are rejected without hanging, that `--auto` approves them, that a `policies` deny beats an agent's allow, and that `--standalone` inherits environment variables and writes to the shared session database. Five runs cost $0.006.
- 2026-11-28: the user decided to route by harness capability rather than task difficulty, with Sonnet 5.5 as the default model. The default mode became `ask` instead of `off`, so every run still needs the user's yes without an extra step to enable it.
- 2026-11-28: deviation from the first design: shell patterns for `.env` files moved from global policies to the two agents, because global policies would also block the user's own sessions (for example `docker compose --env-file .env up`). Production IDs go in a local policies file that plugin updates keep.
- 2026-11-28: slice 2 tests: `tests/opencode.tests.ps1` gave 86 passed, 0 failed on PowerShell 7.6 and Windows PowerShell 5.1.
- 2026-11-28: installed the OpenCode side on this machine (backup in `~/.config/opencode/backups/senior-engineer-20261128-140520`). A Haiku smoke run through the wrapper worked end to end; the worker refused `git commit` and `npm install` on its own. A probe agent allowed to run anything was still stopped by the global policies for `git commit` and reading `.env`, while `git stash list` passed.
- 2026-11-28: a raw `opencode run` started from Git Bash waits on stdin and looked like a hang. The wrapper already closes stdin; the troubleshooting table in opencode/README.md mentions it.
- 2026-11-28: end-to-end test: OpenCode se-worker on Sonnet 5.5 wrote `tests/cases/opencode-gate.cases.json` (38 cases) from a brief, and every case passed on the first run; 2 min 21 s, $0.12. Claude Code checked the file, both test runs, and the session's model (`claude-sonnet-5-5`).
- 2026-11-28: OpenCode se-reader on Sonnet 5.5 reviewed the new code (3 min 33 s, $0.53) and found 5 blockers and 12 smaller issues, all confirmed against the code: the gate parsed only the first OpenCode token and treated any mention of the wrapper as a run; shell reads of keys and saved logins were open; the installer could break a one-line config; the model allowlist could be skipped with a parameter prefix; the lock could race; a process left behind after a timeout could hang the wrapper. Fixes: the gate now uses ShellParser and judges every program; the wrapper checks the model and session itself, takes the lock atomically, and redirects to files; Set-MarkedBlock skips comments, always ends the block with a newline, and parses the result before returning it; se-worker carries its own ask rules; se-reader reads files only through the read tool; more git and secret policies; a file-guard rule for the mode file. 14 gate cases and 3 file-guard cases were added for them.
- 2026-11-28: after the fixes, `tests/opencode.tests.ps1` gave 113 passed and `tests/run-tests.ps1` gave 1052 passed, 0 failed, on PowerShell 7.6 and Windows PowerShell 5.1. Offline wrapper checks with a stand-in CLI gave the documented exit codes (6 for a disallowed model or a bad session ID, 5 for a live lock, 3 for mode off), a stale lock was replaced, and no lock was left behind. A final Haiku se-reader run through the wrapper took 10 s and cost $0.003.
- 2026-11-28: OpenCode API spend for the whole build: about $0.67.

## Pending commit blocks
See the handoff in the session that built this branch. Each slice's files are listed in the plan, and no file belongs to two slices.
