# Back up and restore service data

Read this journey when changing manual backup or restore for a registered service instance. The CLI supports the MySQL default singleton and named PostgreSQL and Valkey instances.

## Focused checks

Run focused Core, dispatcher, and CLI output tests, then execute the real child acceptance with verified local packages:

```sh
Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'ServiceDataBackupTests|ServiceInventoryOutputTests|DispatcherTests/testVerifiedRestoreSurvivesPartiallyFailedRollbackCleanup|DispatcherTests/testRestoreVerificationFailureRollsBackBeforeCleanup|DispatcherTests/testBackupAndProjectMutationsReserveBeforeStartupBarrier|DispatcherTests/testServiceDataBackupInspectAndVerifyNeedNoServiceTarget'
Scripts/tests/service-data-backup-recovery-test.sh
```

Set `VAELEN_SERVICE_PACKAGE_OUTPUT` and `VAELEN_SERVICE_BACKUP_EXTRACTED_ROOT` only when using retained verified fixtures. The acceptance builds the actual `val` product and runs it against a private Core socket, isolated SQLite state, and disposable service data. It uses local PostgreSQL and Valkey package fixtures and the installed MySQL package read-only. Evidence logs are retained outside the disposable root.

The unit suite checks exact inventory, SHA-256, POSIX permission preservation, bounded file chunks, incomplete enumeration, symlink/special-file rejection, unsafe or mismatched manifests, and destination overlap. Dispatcher tests check mutation reservations, stopped/unclaimed identity, one-use and stale-target preview rejection, recoverable replacement, rollback, and retained rollback on cleanup failure. The package-backed CLI acceptance checks create/inspect/verify, native database value round trips, running-service rejection, recovery bundle creation, replay/stale-target rejection, Valkey recovery from both an absent AOF directory and missing AOF manifest while retaining the RDB snapshot, project-claim rejection, unchanged project manifest bytes, stopped cleanup, unchanged host resolver/route state, and an unrelated listener remaining bound.

## Safety and coverage limits

Services must be stopped and cannot have project claims. Valkey `recovery-required` data may be backed up and explicitly replaced from a matching verified bundle only when the data directory is exact, no process evidence exists, and the endpoint is free; this does not enable automatic RDB import, start, or removal. The selected instance record and installed package identity must match. A restore preview expires after five minutes and binds the exact bundle and current target digests. Apply saves and verifies the current data in a sibling recovery bundle before replacing the target. Tests cover runtime rollback failures, not power-loss or process-crash interruption between directory renames. Expiration is enforced but the five-minute boundary is not waited out. Bundles preserve POSIX permission bits, not ownership, ACLs, extended attributes, or resource forks; they are checksummed but unsigned and do not prove authenticity. Package-backed behavior was exercised on the current Apple Silicon host, not through the installed GUI or a signed release.
