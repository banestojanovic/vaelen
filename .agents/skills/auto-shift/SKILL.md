---
name: auto-shift
description: Run the Vaelen queue unattended, one fresh session from the invoking agent per item. Use for /auto-shift, $auto-shift, or "run auto-shift N".
---

Run `SHIFT_ENGINE=codex Scripts/auto-shift.sh [rounds]` in the background (default 5). This starts one fresh `codex exec` session per item with `gpt-6-luna`. It grants the session workspace-write access plus this checkout’s Git metadata for local commits. Claude’s `/auto-shift` path uses `claude -p`; do not launch Claude sessions from this Codex skill. Do not perform queue work in parallel or inspect logs while the script runs. It reports through the current Rex terminal when available, opens no tabs, and never pushes. It stops on a STOP report, failure, a round without a commit, a report without CONTINUE, or the round limit.

When it exits, report the stop reason, commits since start, and the next item from `docs/HANDOFF.md` in at most five lines. Read a log only if a round failed. Do not run it while another writer is editing this checkout.
