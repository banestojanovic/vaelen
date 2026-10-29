# Manage an exact service instance

Read this journey before changing a named service lifecycle. It extends [Persist service instances and claims](service-instance-catalog.md) from inventory into package-backed process management.

## Focused checks

Run the isolated Core lifecycle tests and actual `val` child fixture:

```sh
Scripts/test.sh --filter 'ServiceInventoryOutputTests|ValkeyServiceLifecycleTests'
Scripts/test.sh --filter PostgreSQLServiceLifecycleTests
Scripts/tests/val-service-lifecycle-test.sh
Scripts/tests/valkey-service-lifecycle-test.sh
```

`Scripts/tests/val-service-lifecycle-test.sh` and `Scripts/tests/valkey-service-lifecycle-test.sh` verify generated package archives against their checksummed manifest, extract them with the builder's traversal and link checks, then inject the extracted roots into private Core processes. Each fixture uses a unique test support root, dynamically selected loopback port, private Core socket, and disposable SQLite store. PostgreSQL checks actual `val` child create/status/start/stop/remove, project up/down ownership, loopback endpoint, observed health, claim release, and retained data. Valkey checks omitted-port create idempotency, manual ownership, nonempty data refusal, exact PID/start/executable and live server version/process/port/bind/data identity, cross-instance PID-spoof refusal, dead-process recovery, evidence-write cleanup, AOF value recovery across stop/start, claim release, and retained data. RDB snapshot settings are enabled. If `dump.rdb` exists without an AOF manifest, the service reports `recovery-required`, refuses to start, and prevents removal while preserving the snapshot and instance claim. Manual recovery remains an explicit step; the service does not automatically import the RDB. The focused Core tests check SQLite reopen and exact process re-observation, nonempty data refusal, and live PostgreSQL health. On failure, retain fixture roots and package extraction for diagnosis. Snapshot the data directory, `.env`, claims, unrelated support paths, and any unrelated listener before and after.

## Safety checks

The package driver checks archive digest, exact root inventory, and traversal/link safety before extraction. Core accepts only an injected extracted package directory and does not extract archives. Include port conflict, partial/nonempty initialization directory, unverifiable process identity, shutdown timeout, and removal while running or project claimed. Confirm failures preserve data and process evidence and never signal an unrelated PID. A non-destructive remove releases the manual claim and leaves data intact.

The Valkey update unit path checks a stopped exact 9.1.2 source, prepares a checksummed recovery bundle, copies it to an unclaimed 9.1.3 candidate under a distinct name, path, and port, then starts that target only through its journaled operation. Target startup checks the exact package executable and live version, process identity, endpoint, bind, and data directory. Caller-selected key/value equality probes must pass before the operation becomes `verified`; probe values are not persisted. Focused package-backed acceptance builds and verifies both pinned package archives, starts the genuine 9.1.2 source to write a caller-selected key, stops it, copies its data, starts the genuine 9.1.3 candidate, and verifies the value while asserting source bytes/claims and recovery bundle remain unchanged and target remains unclaimed. Evidence and archive hashes are in `artifacts/verification/valkey-update-20261029/acceptance.74H8LN`. Core startup now converts unfinished update journal phases to durable `recoveryRequired` before project-claimed service recovery, without starting or signalling processes; a fresh-repository test checks idempotence, evidence/data/claim preservation, and blocked start. This does not provide an explicit resume/abandon action, exercise CLI/Settings display, rebind project claims, cover all failure injection points, or verify installed-app behavior. A first actual-package run showed macOS rewrites the live process command string after startup, so ownership matching relies on recorded start time and canonical executable path plus the expected package, data path, and port.

## Coverage limits

Normal Core launches read PostgreSQL from `~/Library/Application Support/Vaelen/packages/postgresql/postgresql-18.6` and Valkey from `~/Library/Application Support/Vaelen/packages/valkey/valkey-9.1.2`. Local fixtures may inject verified extracted package roots. Package acquisition, provenance, and signing remain open release gates. These local generated-package fixtures prove runtime behavior on the current Apple Silicon host only. They do not prove signed/notarized release, repeatable PostgreSQL builds, macOS 14, native Settings interaction, package update, project Valkey bindings, installed-app project controls, or full Herd replacement acceptance. The PostgreSQL fixture exercises project-level restoration, startup, alias reconciliation, and final-owner shutdown through the built `val` child and private Core socket.
