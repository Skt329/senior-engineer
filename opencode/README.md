# OpenCode delegation

This folder lets Claude Code hand coding, research, and review work to [OpenCode](https://opencode.ai), which runs the same Claude models on your Anthropic API key. Claude Code keeps the conversation with you, the decisions, the Claude-only tools (artifacts, claude.ai connectors, desktop app tools), and the final check of every result. Your Claude plan lasts longer, and every run stays visible in the OpenCode app, where you can pick it up yourself.

The design and its trade-offs are in [ADR 0006](../docs/decisions/0006-opencode-delegation.md). The routing rules Claude follows are in the [opencode-delegation skill](../skills/opencode-delegation/SKILL.md).

## Setup

You need the OpenCode desktop app or CLI (tested with v2.4.2) and an Anthropic login inside OpenCode:

```
opencode auth login anthropic --method key
```

The desktop app ships its CLI at `%LOCALAPPDATA%\Programs\ai.opencode.desktop\resources\opencode-cli.exe` without adding it to PATH. The scripts find it there. Set `OPENCODE_CLI` to the full path if yours lives somewhere else.

Then run the installer from the plugin folder:

```
powershell -NoProfile -ExecutionPolicy Bypass -File opencode\Install-OpenCodeConfig.ps1 -WhatIf
powershell -NoProfile -ExecutionPolicy Bypass -File opencode\Install-OpenCodeConfig.ps1
```

The first command shows what would change. The second makes the changes in `~/.config/opencode`, after copying every file it touches to `backups\senior-engineer-<date>`:

| What | Change |
|---|---|
| `agents/se-worker.md`, `agents/se-reader.md` | The two agents Claude Code runs. |
| `AGENTS.md` | Generated from the plugin's `context/core-rules.md`, so OpenCode follows the same rules. |
| `opencode.jsonc` | A `policies` block (hard denies) and a `skills` path to the plugin, between `// senior-engineer:begin` and `// senior-engineer:end`. The rest of the file is left alone. |
| `skills/` | Old copies of the plugin's skills move to the backup, because OpenCode now loads them from the plugin. Pass `-KeepSkillCopies` to keep them. |

Run the installer again after every plugin update. It only rewrites what changed. Restart the OpenCode app afterwards, or run `opencode reload`.

### Your own hard denies

Put machine-specific policies, such as your production project IDs, in `~/.config/opencode/senior-engineer-policies.local.jsonc`, in the same format as [config/policies.jsonc](config/policies.jsonc):

```jsonc
[
  { "action": "tool.use", "resource": "shell:*my-prod-project-id*", "effect": "deny" },
]
```

The installer adds them to the block, and plugin updates keep them.

### A safer gcloud for agents

Pattern rules cannot catch a gcloud command that relies on the default project. If your default gcloud configuration points at production, create a configuration for agents that points at a non-production project, preferably with a read-only account, and set a user environment variable with its name:

```
setx SENIOR_ENGINEER_OPENCODE_GCLOUD_CONFIG "agents-dev"
```

Every delegated run then gets `CLOUDSDK_ACTIVE_CONFIG_NAME=agents-dev`.

## Turning delegation on and off

In Claude Code:

| Command | Effect |
|---|---|
| `/opencode-mode` | Shows the current mode. |
| `/opencode-mode ask` | The default. Claude Code asks you before every OpenCode run. |
| `/opencode-mode on 8` | Runs start without a prompt for 8 hours (12 if you leave the number out), then it goes back to asking. |
| `/opencode-mode off` | Claude Code cannot start OpenCode runs. |

Claude Code proposes delegation itself when you ask for it, when weekly plan usage is at 50% or more or running ahead of the week, when the 5-hour window is at 80% or more, or when a second worker in parallel saves time. In `ask` mode you still approve every run.

## What a run looks like

Claude writes a brief to a file and starts:

```
powershell -NoProfile -ExecutionPolicy Bypass -File opencode\Invoke-OpenCodeTask.ps1 -Brief brief.md -Title "slice 3: token refresh"
```

The wrapper runs `opencode run --standalone --format json --agent se-worker --file brief.md`, never with `--auto`. It allows one worker per repository at a time and stops the run after 30 minutes (`-TimeoutMinutes`). It then prints a summary of about 40 lines: status, cost and tokens, tools used, anything a permission or policy rejected, files edited, shell commands with exit codes, `git status`, and the agent's report. Claude reads that summary, runs the checks itself, reviews the diff, and gives you the commit block as usual.

The raw event stream, stderr, and the summary stay in `%LOCALAPPDATA%\senior-engineer\opencode-runs\<date>-<title>`.

## Continuing the work in OpenCode yourself

Every delegated session shows up in the OpenCode app titled `claude: <title>`. Open it there to read what happened or keep going in it. From a terminal, `opencode mini --session <id>` does the same, with the session ID from the summary.

To pick up a planned feature in OpenCode where Claude Code stopped, open OpenCode in the repository and paste:

```
Read docs/plans/<file>.md and docs/plans/<file>.progress.md.
Execute only the next unchecked slice, exactly as written, and run its verification commands.
Update the progress file, including its Now block, then stop and give me the commit block for that slice.
If anything in the plan is ambiguous or wrong, stop and ask instead of guessing.
```

When you come back to Claude Code, it starts from the progress file's Now block and `git diff`. The two tools share state through files (`AGENTS.md`, the plan, its progress file, the working tree), not transcripts.

## How runs are kept safe

| Layer | Where | What it does |
|---|---|---|
| Gate hook | Claude Code (`hooks/scripts/opencode-gate.ps1`) | Applies the mode, allows only the two agents and the allowed models, denies raw `opencode run` and `--auto` (also inside `bash -c`, `Start-Process`, or `npx`), and asks before the mode switch, the installer, edits to the mode file, and OpenCode commands that change its own config. The wrapper checks the mode and the model again on its own. |
| Policies | Global OpenCode config | Hard denies for every OpenCode session, yours included: git history writes, secret files, printing tokens and environment variables, privilege elevation, irreversible cloud and repository deletes. No rule or saved approval overrides them. |
| Headless runs | The wrapper | Any OpenCode rule that would ask, such as `npm install`, `rm -r`, deploys, or `.env` edits, is rejected inside the run, because a run started without `--auto` cannot ask. In your own OpenCode sessions those rules still ask you. |
| Agent rules | `se-worker`, `se-reader` | No questions, no subagents, no access outside the repository except the plugin's skills, and shell patterns that refuse secret files. `se-worker` carries its own ask rules for recursive deletes, dependency changes, deploys, migrations, and piping into a shell. `se-reader` cannot edit, reads files only through the read tool, and has a read-only shell allowlist. |
| Credentials | Your setup | A read-only gcloud configuration and a read-only database role for agents. This is the real boundary; the patterns above are best effort. |

## Costs

Each summary shows the run's cost. Each session carries about 16,500 tokens of fixed context, which is cached after the first call. While this feature was built, a Sonnet 5.5 worker that wrote 38 test cases and ran the test suite twice cost $0.12, a Sonnet 5.5 review of about 1,500 lines of new code cost $0.53, and small Haiku checks cost under a cent each. `opencode stats --cost --days 7` shows the week's spend. Setting a monthly spend limit on the API key's workspace in the Anthropic Console caps the worst case.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Wrapper exits with code 4 | OpenCode CLI not found. Install the app or set `OPENCODE_CLI`. |
| OpenCode says the agent does not exist | Run the installer. |
| Wrapper exits with code 5 | Another worker is running in this repository. Wait for it, or delete `.git\senior-engineer-opencode.lock` if its process is gone. |
| A raw `opencode run` from a Bash prompt hangs | It is waiting on stdin. The wrapper closes stdin; outside it, add `< /dev/null`. |
| A policy seems ignored | OpenCode drops invalid policy entries with a warning in `~/.local/share/opencode/log/opencode.log`. |

To remove the setup, delete the two agent files and the text between the markers in `opencode.jsonc`, and restore `AGENTS.md` and your skills from the newest backup folder.
