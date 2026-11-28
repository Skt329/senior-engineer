# Workspace facts for AGENTS.md

Claude Code and OpenCode both read `AGENTS.md` at the repository root, so it is the one place for facts about the project's environment. Write names and commands, never secrets. Point to environment variable names and secret managers instead of values.

Add a section like this to the repository's `AGENTS.md` and fill in what applies:

```markdown
## Workspace facts

### Google Cloud
- Non-production project: <id>. Production project: <id>. Agents never touch production unless the user asks for that exact command.
- gcloud configurations: `<name>` (development, the default for agents), `<name>` (production, the user only).
- Services: <Cloud Run service names, regions>.
- Useful log query: `gcloud logging read 'resource.type="cloud_run_revision" AND resource.labels.service_name="<service>" AND severity>=ERROR' --project <non-prod id> --limit 50 --freshness 1d`

### GitHub
- Repository: <owner/name>. Default branch: <main>. CI workflow: <.github/workflows/ci.yml>, check with `gh run list --limit 5`.

### Docker and local services
- Start everything: `docker compose up -d`. Services: <api, worker, db, redis>.
- Logs: `docker compose logs --tail 100 <service>`.
- Images built locally: <names and tags>.

### Local database
- Engine and version: <PostgreSQL 16>, in the `<db>` compose service.
- Connection: environment variable `<DATABASE_URL>` from `.env` (never read or print it). Agents use the read-only role `<role>` when they query.
- Migrations: `<command>`, run only by the user.

### Commands
- Install: `<command>` (the user runs it when dependencies change)
- Test: `<command>`
- Lint and format: `<command>`
- Build: `<command>`
```

## Keeping one source

- Claude Code reads `AGENTS.md` when there is no `CLAUDE.md` in the working directory or above it (Claude Code v2.1.277 or later). If the project also needs Claude-only notes, create `CLAUDE.md` with `@AGENTS.md` as its first line, so the facts load in both tools.
- OpenCode reads `AGENTS.md` from the workspace up to the project root, and falls back to `CLAUDE.md` in a directory that has no `AGENTS.md`.
- Claude Code's auto memory is private to Claude Code. Move facts both tools need into `AGENTS.md`.

## Keeping agents out of production

Patterns in OpenCode's policies can block commands that name a production project, but a command that relies on the default gcloud project slips past them. The stronger guard is credentials:
- Create a gcloud configuration for agents that points at the non-production project, ideally with an account that has read-only roles there.
- Set the user environment variable `SENIOR_ENGINEER_OPENCODE_GCLOUD_CONFIG` to its name. The wrapper passes it to OpenCode as `CLOUDSDK_ACTIVE_CONFIG_NAME`, so every gcloud call in a delegated run uses that configuration.
- Add production project IDs to `senior-engineer-policies.local.jsonc` next to the OpenCode config (see opencode/README.md) so commands that name them are blocked outright.
