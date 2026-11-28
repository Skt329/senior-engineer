# Progress file template

The progress file lets any session, or a different model or tool, pick up the work exactly where the last one stopped. Claude Code and OpenCode both read it, so it is also how work moves between them. Keep it next to the plan as docs/plans/YYYY-MM-DD-<slug>.progress.md and update it after every step, not at the end. Rewrite the Now block at every handoff.

```markdown
# Progress: <plan title>

Plan: docs/plans/YYYY-MM-DD-<slug>.md
Branch: feature/<slug>
Last updated: YYYY-MM-DD HH:MM by <agent or person>

## Now
Holder: <Claude Code | OpenCode session ses_... | the user>, since YYYY-MM-DD HH:MM
State: <one line: what is finished and what is half-done in the working tree>
Next: <the exact next action>
Open questions: <or none>

## Slices
- [x] 1. feat(auth): add refresh token model and migration
- [~] 2. feat(auth): add token refresh endpoint
- [ ] 3. docs(auth): document the refresh flow

Markers: [ ] to do, [~] in progress, [x] done and committed, [!] blocked (say why below)

## Log
- YYYY-MM-DD: slice 1 done by Claude Code. `pytest tests/auth -q` gave 14 passed. Committed by the user.
- YYYY-MM-DD: slice 2 done by OpenCode se-worker (session ses_...), checked by Claude Code. It deviates from the plan: the token table needs an index on user_id; the plan section was updated.

## Pending commit blocks
<finished slices the user has not committed yet, each with its ready-to-paste block>
```
