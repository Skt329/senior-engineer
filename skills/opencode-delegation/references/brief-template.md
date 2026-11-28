# Brief templates

OpenCode reads the brief as an attachment to its first message and knows nothing else about the task. Write it so a capable engineer who has never seen this conversation could do the work without asking anything.

## Worker brief (se-worker)

```markdown
# Brief: <title>

## Goal
<One or two sentences: what should be true when the work is done, and why.>

## Read first
- <file or plan section, for example docs/plans/2026-11-28-x.md, slice 3>
- <the code the change touches>

## Scope
Change only: <paths or globs>
Do not touch: <paths, or "anything else">
Out of scope: <related work that must wait>

## Decisions already made
- <library, data shape, naming, error handling choices the worker must not reopen>

## Steps
1. <exact step, with function signatures, types, and file paths>
2. <...>

## Verify
- `<command>`: expect <result, for example "14 passed">
- `<command>`: expect <result>

## Progress file
<path, or "none">. Mark the step, add a log line with the commands and results, and rewrite the Now block.
```

## Reader brief (se-reader)

```markdown
# Brief: <title>

## Question
<What Claude Code needs to know, in one or two sentences.>

## Where to look
- <directories, files, a PR number, a log query, a gcloud project that is not production>

## What a good answer contains
- <for example: every file that reads the token, with line numbers>
- <for a review: the plan section the change must match, and the checklist to apply>

## Limits
<anything off limits, such as a production project, or "none">
```

## Example

```markdown
# Brief: slice 3, token refresh endpoint

## Goal
Clients can trade a refresh token for a new access token without signing in again. Tokens rotate on every use.

## Read first
- docs/plans/2026-11-20-refresh-tokens.md, slice 3
- app/auth/tokens.py and app/api/routes/auth.py

## Scope
Change only: app/auth/tokens.py, app/api/routes/auth.py, tests/auth/test_refresh.py
Do not touch: migrations, settings, anything under app/billing

## Decisions already made
- Refresh tokens are opaque strings stored hashed with hashlib.sha256 in the refresh_tokens table from slice 1.
- Reusing a rotated token revokes the whole token family (return 401).

## Steps
1. In app/auth/tokens.py add rotate_refresh_token(token: str, now: datetime) -> TokenPair. ...
2. Add POST /auth/refresh in app/api/routes/auth.py taking {"refresh_token": str} and returning TokenPair. ...
3. Tests in tests/auth/test_refresh.py: test_refresh_rotates_token, test_reused_token_revokes_family, test_expired_token_rejected.

## Verify
- `pytest tests/auth -q`: expect all passed, 3 new tests
- `ruff check app tests`: expect no findings

## Progress file
docs/plans/2026-11-20-refresh-tokens.progress.md
```
