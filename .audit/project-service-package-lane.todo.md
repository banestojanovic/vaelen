# Project service package build lane

## Architect phases

- [x] Ground. Read the package spike and build inputs; verify relocation behavior against copied installs.
- [x] Sketch. Compare a single-driver design with a Make-owned immutable artifact graph, then choose one owner for the package contract.
- [x] Agree. Proceed without a checkpoint because the user asked to continue the goal and made no approval gate.
- [x] Implement. Build a pinned arm64 package lane with checksummed output and relocation smoke coverage. Same-host PostgreSQL repeatability is now verified.
- [ ] Scrap. Revisit the sketch only if implementation shows repeated workarounds or a wrong boundary.

## Throughput checkpoint

- [x] **Blocking first steps.** Confirm source archive pins, macOS target, package layout, and relocation assumptions before implementation.
- [x] **Independent workstreams.** None. PostgreSQL, ICU, Valkey, package output, and its manifest share one build pipeline and should be owned together.
- [x] **Shared mutable state.** Use a private temporary build root and explicit output directory. Do not edit upstream source archives or the canonical checkout during builds.
- [x] **Smallest safe decomposition.** One Luna implementation owner is appropriate because the build script, package manifest, and relocation checks are one coupled deliverable. The lead owns shape, verification, and integration.

## Acceptance

- [x] Download or reuse only the pinned PostgreSQL 18.6, ICU 78.3, and Valkey 9.1.2 source archives after SHA-256 verification.
- [x] Build arm64 packages with the project minimum macOS target and no Homebrew runtime dependency.
- [x] Produce a versioned manifest with source pins, build options, package archive digests, architecture, and included license notices.
- [x] Extract each archive under a different prefix while hiding its build install prefix; initialize and use PostgreSQL with ICU and Valkey, then stop both cleanly.
- [x] Verify same-host repeatability with two independent full builds using one canonical temporary build path; compare complete archive bytes and rerun the standalone verifier on both outputs.
- [ ] Preserve the full legal/provenance review as an open release gate; this lane does not claim shipping approval.

## Current evidence and remaining gates

- Two independent fixed-prefix builds both pass the standalone verifier, including fresh extraction, PostgreSQL initialization with ICU and PL/pgSQL, Valkey PING/SET/GET, and clean shutdown.
- Valkey is repeatable on this host and toolchain: both archive digests are `c66a00031a445c96474c8a9d95071ea74d5cd6b4d13b55f25b66d1a5f72477a5` with zero payload inventory differences.
- PostgreSQL repeatability was verified on 2026-10-28 using two separate full builds with the same pinned inputs and toolchain. Both `postgresql-18.6-macos14-arm64.tar.gz` archives have SHA-256 `db14ab813a02c6b00dea27de7be0097698281f1d0d6b8b57a51e6fc712d14207`; both Valkey archives have SHA-256 `c66a00031a445c96474c8a9d95071ea74d5cd6b4d13b55f25b66d1a5f72477a5`. Extracted `bin/postgres` hashes also match, and both outputs pass the standalone verifier. Evidence outputs: `/private/tmp/vaelen-service-package-repro-20261028/run3` and `run4`.
- PostgreSQL records configure arguments, including compiler and ICU paths, in the server binary. The builder now uses an exclusive canonical `/private/tmp/vaelen-service-package-build` workspace so those arguments remain identical across independent invocations. It refuses a preexisting path and removes only the directory it created, after checking its device/inode identity. No UUID stripping or post-link binary rewriting is used. Repeatability evidence applies to macOS 27.0.1, Xcode 27.1, Apple clang 21.0.0, and the captured SDK 27.0 toolchain; it does not prove cross-toolchain reproducibility or execution on macOS 14.
- The emitted manifest now records same-host repeatability for both packages as verified. Release gates remain open for complete license review, authenticated upstream provenance, signing/notarization, and execution on macOS 14.
- The 2026-10-27 freshness check found the pinned Valkey 9.1.2 package is behind official Valkey 9.1.3, released 2026-10-26 with SECURITY urgency and a heap-buffer-overflow fix (GHSA-f4q9-j22m-xqq9). The package lane must not ship 9.1.2 without an explicit risk decision. Existing Vaelen records, project declarations, and health checks identify the exact `valkey-9.1.2` package, so replacing its bytes in place would falsify durable package identity. Add 9.1.3 with an explicit compatibility/update path, then rerun package and service lifecycle acceptance. Source: https://github.com/valkey-io/valkey/releases/tag/9.1.3.
- A preliminary technical notice inventory compared the notices inside the generated archives with their pinned source files. The archive includes PostgreSQL `COPYRIGHT`, ICU `LICENSE`, Valkey's complete two-license `COPYING`, and the dependency license/source notices recorded in the manifest. The pinned notices identify permissive PostgreSQL, Unicode-3.0, BSD-3-Clause, MIT, Boost-1.0, and CC0/BSD-2-Clause terms. Keep the full notice files; do not collapse the dual or alternative terms into a single SPDX label. This is a maintainer inventory, not legal advice or final counsel approval. Primary sources: https://www.postgresql.org/about/licence/, https://unicode.org/policies/licensing_policy.html, https://github.com/valkey-io/valkey/blob/9.1.2/COPYING.
- The verifier inventories the exact expected package root and rejects files or additional roots beside it. Focused fixture suite: 12 tests passed. The wrapper test and `Scripts/test.sh --filter ProjectEnvironmentTests` passed in the canonical checkout.
- The independently reviewed archive-root issue is fixed and covered by two negative fixtures. No files or binary outputs are committed by this work.

## Valkey security update proposal — owner decision pending

Recommended default: keep existing `valkey-9.1.2` package identities and data untouched, add `valkey-9.1.3` as a separately verified package, and make any instance upgrade an explicit, version-targeted operation. Do not replace package bytes in place or silently switch project bindings. This default is recorded pending owner confirmation; no resolution or installation behavior changes in this slice.

Bounded acceptance for a future upgrade slice:

- Verify the pinned 9.1.3 source digest, complete notices, arm64 package contents, relocation, and runtime smoke behavior before adding it to the package catalog.
- Keep existing 9.1.2 instances startable and identifiable after 9.1.3 is added. Project declarations and manual claims remain bound to their exact recorded package.
- Require explicit selection of a target instance and version. Preserve the source instance and its data until the target instance is healthy and caller-visible data checks pass.
- Cover successful copy/restore, preflight refusal, interrupted upgrade, startup failure, health failure, and cleanup uncertainty. On failure, retain the old instance and all recovery material; never delete a data directory as rollback.
- Verify process identity, endpoint ownership, project aliases, and shared-owner behavior through stop, upgrade, failure recovery, and subsequent `up/down`.
- Keep legal review, authenticated source provenance, signing/notarization, and macOS 14 execution as separate release gates. PostgreSQL bit-for-bit repeatability is verified only for the recorded same-host toolchain.

Status: pending owner decision on this default and on the user-facing confirmation required before starting the future update implementation. Package resolution and installation remain unchanged until that decision is confirmed.

## Evidence

- Initial PostgreSQL relocation failed because `initdb` linked to `libpq.5.dylib` at the build prefix.
- Rewriting PostgreSQL internal Mach-O references to `@rpath/libpq.5.dylib` and adding loader-relative library search paths allowed the copied package to initialize and run with the original prefix hidden. ICU sorting and PL/pgSQL passed.
- A copied Valkey package ran `PING`, `SET`, and `GET` with its original prefix hidden.
- The Valkey 9.1.2 source tarball matched the Valkey project's published SHA-256 `19c23908e7d57e8d91ef85b41f5646307582f10f4f0fb999bbf89ed24ec9c983`.

## Architecture choice

Use one Python standard-library driver with a closed PostgreSQL and Valkey recipe set, one source lock, immutable checksum-verified source archives, fresh build workspaces, one archive writer, and one output manifest. Publish the complete package directory atomically only after both extracted packages pass inventory, Mach-O, and runtime checks. Keep a separate `verify` command so maintainers can validate received archives without rebuilding them.

The alternative was a Make-owned DAG with immutable receipts for source, ICU, engine install, package tree, and archive stages. That structure can reuse expensive builds and schedule PostgreSQL and Valkey independently, but requires receipt schemas, invalidation, concurrency locking, moved-workspace rules, and recovery when a smoke test hides an install prefix. No measurement shows that avoiding rebuilds or adding parallelism warrants this state for two packages. Keep only source archives in the verified cache. Build artifacts remain private to one invocation.

The two architecture drafts converged on the one-driver design. A separate graph candidate then specified the DAG and receipt design. One read-only Sol cross-check scored both original drafts 22/25 and recommended the driver with atomic directory publication, exact payload inventories, notice checks, and whole-package relocation checks. All design seats used the same model family, so this was independent-context comparison rather than model-diverse review.

The manifest will be an aggregate `manifest.json` for the fixed pair. It records package identities, source and recipe hashes, captured toolchain, platform and deployment target, sorted payload inventories, notice-file digests, archive names and SHA-256 values. It excludes temporary paths and wall-clock values. Canonical archive bytes are expected to repeat for the same prepared payload; bit-for-bit native source builds remain an open question.
