# Handoff

## Current

Updated 2026-10-31.
Done: Step 0 archived the complete pre-trim tree on local branch `archive/valkey-recovery` at `843fb6c`. Removed Valkey update, RDB recovery, project rebind, and manifest editing paths while retaining Valkey lifecycle, `REDIS_*` bindings, shared stopped-service backups, and schema migrations. The Debug Settings fixture builds and opens Service Data (evidence: `artifacts/verification/step0-trim-20261031-retry`); focused lifecycle, inventory, project environment, and backup end-to-end tests pass. Focused PHP provider suites pass with explicit skips when their verified feed or archives are absent; those real-package journeys remain unverified without the cache. Full `Scripts/test.sh --skip-update --disable-automatic-resolution` remains failing in `MySQLRuntimeLifecycleTests.testStartReadinessIsBoundedWhenMysqlAdminHangs` with `MySQL client command timed out`, reproduced by running that suite alone.
Next: Step 1 in `docs/NEXT-PLAN.md` (workspace window and Mail).

## Cautions

- The tree has a large uncommitted diff from earlier Valkey/backup work. Step 0 starts by committing it to a local archive branch; do not discard it before that.
- A schema-13 state database exists. Never run an older app build against it.
- Temp recovery roots may exist under `/private/tmp/vaelen-*`. Inspect ownership before deleting; they are not a task.
- No installed-app, DNS, PF, trust, or credential state is changed by development work without an authorized, user-facing action.
