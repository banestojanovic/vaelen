# Valkey instance update design

## Decision

Update an instance by preparing a separately named successor that uses the new exact package identity. Do not change the package identifier, data directory, or executable of the existing instance in place. Keep the 9.1.2 source instance and a verified source-version recovery bundle until the owner explicitly retires them.

This follows the recorded direction to preserve exact package identities and makes the old instance an immediately usable rollback. A successful update prepares a candidate; it does not silently rewrite project declarations or move project claims.

## Proposed flow

1. Preflight the exact source instance, package ID, data path, endpoint, process evidence, and manual/project claims. Require verified process identity and a stopped source for a consistent cold copy. Refuse recovery-required, identity-unverified, path-mismatched, or endpoint-conflicted state.
2. Create and verify a recovery bundle bound to the source instance and source package ID. Do not relax ordinary restore's exact-identity check to make the cross-version path work.
3. Create a separately named target instance with an unused endpoint and its exact installed package, such as `valkey-9.1.3`. Copy verified source data to the new target path through a distinct migration operation that records both source and target identities.
4. Start the target and verify process identity, exact executable/package version, endpoint, data path, protocol health, and caller-selected key/value probes. A generic PING or key count alone is insufficient to claim caller-visible data equivalence.
5. Present the source and target identities, endpoints, data paths, recovery bundle, probe results, and all projects claiming the source. Rebinding a project is a separate reviewed and explicitly confirmed operation; do not rewrite project files or claims during preparation.
6. Keep the source instance, source data, and recovery bundle after success. Retiring them is a separate explicit action after the owner confirms every consumer uses the target.

## Interruption and failure behavior

- Persist an operation record before creating target state. Record source/target IDs and package IDs, canonical data paths, endpoints, recovery bundle digest, copy digest, phase, and process evidence.
- On failure before target start, keep source and recovery bundle intact. Retain uncertain target state for diagnosis; clean it only after exact path, process, endpoint, and claim ownership checks prove it is safe.
- On target start, health, or probe failure, stop only the verified target process. Preserve source data, recovery bundle, and target files. Never restore over or delete the source as rollback.
- On Core restart with an unfinished operation, report recovery-required and block automatic cleanup, start, or claim promotion until the operation is explicitly resumed or safely abandoned.
- If project rebinding fails or is interrupted, preserve both instances and all claims whose ownership cannot be verified. Reconciliation must continue to use each durable exact package identity.

## Acceptance evidence required before implementation is complete

- Successful 9.1.2 to 9.1.3 preparation with distinct exact IDs, paths, and ports; source bytes and package identity unchanged; target exact-version health and caller-selected probes pass.
- Refusal before mutation for running or identity-unverified source, recovery-required source, occupied target port, wrong package contents, project ownership conflicts, and invalid probe input.
- Failure injection during bundle creation, data copy, target launch, health, probe, operation-record persistence, Core restart, and explicit project rebinding. Every case retains source data and a verifiable recovery bundle.
- Shared project claim behavior is explicit; no project binding changes until its own reviewed confirmation succeeds.
- CLI and native Settings show the same source/target identity and operation state through Core.
- Installed signed-app acceptance uses disposable service data and exact verified 9.1.2/9.1.3 package artifacts. It does not use or mutate real service data.

## Scope boundaries

This design does not install packages, change package resolution, modify an existing instance, change project files, move claims, or mutate installed app state. It does not claim upstream data-format compatibility from matching major/minor versions; the target must actually load and pass caller-selected probes. Source provenance, full license review, signing/notarization, and macOS 14 execution remain separate package release gates.

## Progress — 2026-10-29

Implemented the durable operation journal foundation in schema 10. The initial record binds distinct exact Valkey source and target records, paths, ports, and a recovery-bundle destination. Insertion checks the source record, missing target, all catalogued service ports, and overlap with unfinished operations in one SQLite transaction. Compare-and-set transitions preserve package/data identities, digests, timestamps, and target process evidence. Reads reject disagreement between the indexed columns and encoded payload. Schema migration and old-schema fixture coverage pass.

Evidence: `artifacts/verification/valkey-update-journal-20261029/`. The focused Core tests passed 71 cases; one actual-CLI test was skipped because `VAELEN_VAL_EXECUTABLE` was not supplied. Two fresh read-only Sol reviews resolved the first review's five P2 findings; the correction review reported no remaining actionable findings.

Implemented source preflight and verified recovery-bundle creation, followed by separate target materialization from that source-version bundle. Materialization validates the exact 9.1.3 package version, rechecks the stopped source and live/catalogued target endpoint, verifies the bundle digest and identity, copies to a new data path, compares the copied-tree digest, then atomically publishes the unclaimed target record and advances the journal. Failures after `targetCreated` retain the unfinished operation and block normal start/removal. Package stand-ins exercise both version gates, digest preservation, claim preservation, wrong-version refusal, and preparation-to-materialization catalog endpoint conflict. A fresh read-only correction review found no remaining actionable findings after fixes for substring version matching and endpoint ownership.

Evidence this slice does not cover genuine package behavior, any service process, target start/health/caller probes, Core restart recovery, CLI/Settings display, project rebinding, or installed-app behavior. The journal's catalog checks still require a live endpoint check; the materializer performs both checks but has not completed the remaining recovery lifecycle.

## Progress — 2026-10-29, target startup and probes

Added an operation-scoped target start from `.dataCopied`. It revalidates the source is stopped, source/target catalog identities are unchanged, the recovery bundle and copied data digests still match, and the target endpoint is clear. The normal start/status path continues to report update-in-progress for both instances and rejects ordinary starts. The scoped path records target process evidence, checks exact executable version and the live endpoint/data directory, runs caller-selected key/value equality probes against the target, and advances to `verified` only after every probe matches. The operation journal records probe keys and match outcomes, not expected or actual values. Failed health or probes attempt to stop only the child spawned by this update call, retain source/bundle/target data, and journal recovery-required with any available evidence; preexisting process evidence is left untouched.

Verification: `Scripts/test.sh --skip-update --disable-automatic-resolution --filter 'ValkeyServiceLifecycleTests|ValkeyServiceLifecycleEndToEndTests|ValkeyUpdateOperationTests'`, the full `Scripts/test.sh` run, and `Scripts/tests/valkey-service-lifecycle-test.sh` all passed. The package-backed test wrote a caller-selected value on the 9.1.2 source, copied its stopped data, started the genuine 9.1.3 target, matched the value, and asserted unchanged source bytes/claim and recovery bundle plus no target claim. Archive hashes and captured output are at `artifacts/verification/valkey-update-20261029/acceptance.74H8LN`. One initial run exposed that macOS changes the live `ps` command string after launch, so exact command-string comparison was removed; process matching uses PID-associated start time and canonical executable path plus package, data path, and port checks. Failure cleanup retains evidence before cleanup, tracks the child at spawn, and preserves uncertain test fixtures. A fresh read-only Sol correction review found no remaining actionable issues.

Still open: explicit resume/abandon behavior, CLI and Settings operation display, project rebind confirmation and failure handling, failure injection across journal/start/probe boundaries, and disposable signed installed-app acceptance. Package provenance/licensing/signing and macOS 14 are separate release gates. Runtime package selection and project claims remain unchanged.


## Progress — 2026-10-29, interrupted-operation reconciliation

Core startup now scans unfinished Valkey update journals before project-claimed service recovery. Every unfinished phase becomes durable `recoveryRequired` with the prior target process evidence, or evidence found at the target runtime path, carried forward. Reconciliation does not start or signal processes, remove candidate data, or change claims. The transition is idempotent and compare-and-set. Ordinary starts and status remain blocked by the unfinished journal until a future explicit recovery action exists.

A fresh SQLite repository and Valkey module test creates a real `.dataCopied` operation through source backup and target materialization, reopens the repository, runs reconciliation, and verifies the phase, retained target evidence and bytes, unchanged source claim, unclaimed target, idempotent second pass, and refused target start. A package-backed private-Core startup test confirms reconciliation occurs before project-claimed service recovery, blocks starts on both operation instances, creates no process evidence, and retains data, backup, and claims. Focused lifecycle, journal, catalog, and dispatcher suites and package-backed acceptance pass. A fresh read-only Sol review found no actionable findings. The full suite remains red on existing PHP provider cache/catalog fixtures and a PHP Settings expectation; retained log: `.audit/test-failures/swift-test.WGlmOA`.

Still open: explicit operation inspection and recovery/abandon semantics, CLI and Settings presentation, project rebind confirmation and failure handling, remaining failure injection, and signed installed-app acceptance. Package provenance/licensing/signing and macOS 14 are separate release gates.
