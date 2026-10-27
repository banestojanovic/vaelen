# Service data backup and recovery handoff

Date: 2026-10-27

## Status

The manual backup and recovery feature is implemented and passed focused regression checks plus a live three-engine acceptance run. The feature work is on branch `codex/service-data-backup-recovery-impl-r2-20261027` in `/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-impl`, based on `d66ccfab87c4e09c5ce89eb5fd1ce45a37a5ddcc`. The canonical checkout at `/Users/banes/Code/apps/vaelen` was not edited. This handoff is included with the accepted feature; read the branch tip to identify its commit.

## User-facing behavior

The CLI now supports:

```sh
val service backup create <mysql|postgresql|valkey> <instance> <new-bundle-path>
val service backup inspect <bundle-path>
val service backup verify <bundle-path>
val service backup preview <engine> <instance> <bundle-path>
val service backup apply <engine> <instance> <bundle-path> --token <preview-token>
```

Backups contain the native data directory in a versioned bundle (`manifest.json` and `data/`). Services must already be stopped. The operation requires the exact registered identity, keeps the manual owner claim, and rejects project-owned targets. Restore requires a five-minute, one-use preview token bound to the bundle and current target. Apply creates a verified recovery bundle before replacing target data and keeps the service stopped.

Included engines are the MySQL default singleton, PostgreSQL named instances, and Valkey named instances. This does not add a GUI, scheduling, cloud sync, Mailpit backup, configuration/credential backup, package acquisition, or signed/authentic bundles.

## Safety design and corrected findings

- File and directory paths are validated; symlinks and special files are rejected. File bytes are hashed in bounded chunks. Verification checks exact contents, sizes, hashes, types, and POSIX permission bits.
- Directory enumeration errors now fail the operation. A negative-control run against the old implementation demonstrated that a `0300` directory could otherwise produce a successful incomplete bundle; the negative test failed as expected, then the fix was restored and the focused suite passed.
- Core work runs outside the actor behind a reservation. Conflicting service and project mutations reserve admission before startup-recovery awaits and remain reserved for their full async lifetime. Read-only status requests remain available.
- Restore staging and promotion use sibling paths on the target volume. If promotion/verification fails, rollback is attempted. If cleanup of the old rollback tree fails after restored data is verified, the restored target remains in place and the retained rollback path is returned to the caller.
- CLI paths are expanded and made absolute before IPC, so relative paths resolve from the invoking CLI's working directory rather than Core's.

## Verification

Focused checks passed:

```sh
Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'ServiceDataBackupTests|ServiceInventoryOutputTests|DispatcherTests/testVerifiedRestoreSurvivesPartiallyFailedRollbackCleanup|DispatcherTests/testRestoreVerificationFailureRollsBackBeforeCleanup|DispatcherTests/testBackupAndProjectMutationsReserveBeforeStartupBarrier|DispatcherTests/testServiceDataBackupInspectAndVerifyNeedNoServiceTarget'
```

The all-engine live acceptance passed:

```sh
Scripts/tests/service-data-backup-recovery-test.sh
```

Evidence: `/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-fixtures/service-data-backup-20261027-153700.log` (794 KB). It used the real `val` executable and an isolated private Core/data root, with the installed MySQL 8.4.11 package read-only and verified PostgreSQL 18.6/Valkey 9.1.2 fixtures. It created, inspected, and verified all three backups; restored changed data; verified original values with each engine's own client; checked running-service rejection, one-use token replay rejection, stale-target rejection, manual/project ownership, and unchanged project manifest bytes. It compared `scutil --dns`, `/etc/resolv.conf`, `/etc/resolver` content, and the default route before/after, and confirmed an unrelated loopback listener stayed bound. All fixture-managed services were stopped and the private data root was removed on success.

Exactly one fresh read-only Sol review confirmed the four corrected findings and reported no remaining actionable implementation findings. The final staged diff passed `git diff --cached --check`.

The full `Scripts/test.sh --skip-update --disable-automatic-resolution` run failed in unrelated PHP provider-cache/catalog tests because this fresh worktree lacks PHP feed/package artifacts (including absent `php-8.0.30` archives and cached provider feeds for several versions). Full log: `.audit/test-failures/swift-test.llJoqb`. Backup-specific focused tests and live acceptance passed independently.

## Retained fixtures and process state

Verified package fixtures are outside `/private/tmp` and should be retained for reruns:

- `/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-fixtures/packages` — 37 MB, official archive bundle, verified by `Scripts/build-service-packages.py verify`.
- `/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-fixtures/extracted` — 102 MB, extracted PostgreSQL/Valkey fixture packages.

At handoff, no `mysqld`, PostgreSQL, Valkey, XCTest, or service-acceptance process from this feature remained running. Two earlier failed private test roots remain because the automatic safety review rejected their exact deletion command; do not retry via another deletion command:

- `/private/tmp/vdb-116ACCBB-05CF-4378-9943-4BF3070AD06F` — 459 MB.
- `/private/tmp/vdb-9EACC37E-C043-48C7-9CC5-4FB9955B7962` — 419 MB.

They are stopped generated fixtures from prior failed runs. Their logs are retained under `.audit/test-failures/`.

## Limits and follow-up

- Power-loss/crash interruption between the two directory renames has not been fault-injected. Runtime failures are covered, but crash durability is not claimed.
- Token expiry is enforced in code (300 seconds), but no test waits through the expiry boundary. Token replay and target-staleness are covered by the live acceptance.
- The manifest preserves POSIX mode bits, not ownership, ACLs, extended attributes, resource forks, or Finder metadata. Backup digest detects accidental changes; bundles are not signed and do not prove authenticity.
- The full suite needs the separate PHP provider fixtures refreshed or restored before it can pass in this worktree.
- No push was made. The original user authorized a commit after acceptance; this branch contains that accepted feature commit. Do not push unless separately requested.

## Next agent prompt

Continue from the accepted service data backup/recovery feature in `/Users/banes/.codex/worktrees/vaelen/service-data-backup-recovery-impl` on `codex/service-data-backup-recovery-impl-r2-20261027`. Read this handoff first, confirm the branch tip and worktree status, and do not recommit or push this feature. Preserve the verified package fixtures. The full test suite's known failure is unrelated missing PHP provider cache artifacts; see `.audit/test-failures/swift-test.llJoqb`. Crash/power-loss behavior and token-expiry boundary remain untested. If those limits need closure before release, add contained tests; otherwise proceed to the next user-facing Herd replacement gap with this feature as completed context.
