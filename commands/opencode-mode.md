---
description: Show or set OpenCode delegation (off, ask before each run, or on for some hours)
argument-hint: "[off | ask | on [hours] | status]"
disable-model-invocation: true
---

Run this command with the PowerShell tool, exactly as written, and show the user its output and nothing else:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/opencode/Set-OpenCodeMode.ps1" $ARGUMENTS
```

If `${CLAUDE_PLUGIN_ROOT}` was not replaced with a real path, use the senior-engineer plugin's root folder instead: the folder that contains `opencode/Set-OpenCodeMode.ps1`, two levels above the opencode-delegation skill's base directory.

The senior-engineer gate asks the user to approve this command. That prompt is expected.
