# Agent handoff

Read the Current block, then `AGENTS.md`, `docs/NEXT-PLAN.md`, and the relevant verification skill. Preserve unrelated working-tree changes and inspect the branch before writing.

## Current

Updated 2026-10-29 by Codex.
Done: Project-service recovery (`a075d92`), Valkey 9.1.3 package proposal/build lane, PHP redirects (`91b689c`), schema 8-to-9 acceptance (`d66ccfa`), PostgreSQL package repeatability, Valkey snapshot-loss prevention (`e8ae8c5`), manual service data backup/recovery (`0f51b70`, safety fixes `5f8b800`), and native named-instance backup/restore Settings (`fdb89e8`). Added schema-10 Valkey update journal, source preflight, verified recovery-bundle preparation, distinct target copy, operation-scoped target start, exact executable/package health, and caller-selected key/value probes. Ordinary runtime resolution and project claims remain unchanged.
Checked: Focused and full Swift tests pass. Package-backed acceptance built and verified the pinned 9.1.2 and 9.1.3 archives, then passed the existing real 9.1.2 `val` child lifecycle and the new Core update test that copies caller data to 9.1.3 and checks its value with the target process running. Source bytes, source claim, recovery bundle, and unclaimed target were asserted. Archive SHA-256 values and run output are in `artifacts/verification/valkey-update-20261029/acceptance.74H8LN`. The first package-backed attempt exposed that macOS rewrites the live `ps` command after launch; process matching now uses recorded start time and canonical executable identity, and failed-start cleanup only signals a child launched by that call. A fresh read-only Sol correction review found no remaining actionable issues. `git diff --check` passes.
Unverified: Core restart recovery, CLI and Settings display, explicit project rebinding, failure injection across every journal boundary, and signed installed-app update remain. Package provenance/licensing/signing, macOS 14 execution, live Settings-to-Core backup/restore, prior crash windows, metadata preservation, and schema rollback limits remain open.
Next: Continue `docs/NEXT-PLAN.md` item 3 with restart recovery and durable operation display, then explicit user-confirmed project rebinding. Keep package resolution, ordinary runtime resolution, and project claims unchanged until isolated behavior passes.
Traps: Recovery-required Valkey remains blocked from automatic start/removal. Preserve the exact source package, service data, projects, installed app, and unrelated dirty files. Do not mutate real service data or installed state.
Remaining storage items, inspected 2026-10-28:
- `~/Library/Application Support/Vaelen-dev-harness` is 5.2 GiB. It holds 16 dated updater runs, each with a `state-v8-before.sqlite` registry snapshot (six or seven project records), run evidence, and old `app-before.app` copies; one run also has `legacy-system-app.app`. Five previous-app backups are in `legacy-application-backups/`. No Vaelen processes were running. User explicitly authorized removing this directory; the removal command was rejected again by automatic review (`rm -f style commands are not permitted`). Do not retry it through another deletion method.
- `/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-fixtures` is 143 MiB of PostgreSQL/Valkey fixture packages and logs. Removal was rejected in the same cleanup review; do not retry by another method.
- `.audit/test-failures/` retains about 1.9 MiB of Swift failure logs. Their removal was rejected with the fixture cleanup; preserve and do not retry by another method.
- Previously inspected `/private/tmp` paths remain: 779 MiB `vaelen-recovery-build-20261028`; 774 MiB `vaelen-db-badge-build`; 766 MiB `vaelen-dbprov-settings-build`; seven `vaelen-dbprov-*` build roots at about 190 MiB each (`E0F53AAA-DAFF-4090-9470-8E195BCA1106`, `DF7D03A8-3AF8-4533-9517-596BCD0348FB`, `926D17EC-19E5-47A4-B31F-3FBB6D9A2577`, `80CA47AD-16D0-4899-8DAA-119F08954FF0`, `463CD272-02F5-40C4-8497-F7AD5A4E2D92`, `23E41923-7948-4C57-8B48-FDFF095E8C62`, `1A6EDA7D-91E6-4620-8272-5F437DA87CF4`); and 71 MiB `vaelen-laravel-boot-probe.6cgu9y`. Earlier review blocked this private-temp cleanup; do not retry those paths through another command.

## Standing

- Work one item at a time and keep one writer per checkout.
- Full product tests: `Scripts/test.sh`; focused tests: `Scripts/test.sh --skip-update --disable-automatic-resolution --filter <SuiteOrTest>`.
- Keep verification evidence and state simulated or unverified coverage explicitly.
- Do not mutate an installed app or real project without specific authorization.
