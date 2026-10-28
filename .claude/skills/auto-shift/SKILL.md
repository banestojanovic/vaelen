---
name: auto-shift
description: Run the Vaelen queue unattended, one fresh Claude /shift session per item. Use for /auto-shift or /auto-shift 3.
disable-model-invocation: true
---

Run `SHIFT_ENGINE=claude Scripts/auto-shift.sh [rounds]` in the background (default 5). This starts one fresh `claude -p` session per item. Do not perform queue work in parallel or inspect logs while it is running. It updates the nearest Rex terminal when one exists and never opens tabs or pushes. It stops on STOP, failure, a round without a commit, a report without CONTINUE, or the round limit. When it exits, report the stop reason, commits since start, and the next item from `docs/HANDOFF.md` in at most five lines. Open a log only when a round failed.
