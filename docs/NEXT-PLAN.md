# Next plan

Queue owner: the project owner. A queue item is not approval for destructive, privileged, installed-app, or real-project actions. Use one small item per commit; preserve unrelated checkout changes.

## Current priorities

Items below reconcile the current handoff with the open acceptance records. A queue item is not permission to change installed-app state, global services, or real project data.

1. **Resolve the outstanding owner decisions** — decide the recovery disposition for the earlier schema-update fixture incident and whether to add Valkey 9.1.3 as a separately identified package with an explicit update path. Preserve the retained snapshots and leave package resolution unchanged until those decisions are recorded. See `docs/HANDOFF.md`, `.audit/schema9-update.todo.md`, and `.audit/project-service-package-lane.todo.md`.
2. **Close the remaining service package release gates** — finish the full license review, authenticated source provenance, signing/notarization, and macOS 14 execution checks. PostgreSQL same-host repeatability is now verified on the recorded macOS 27/Xcode 27.1 toolchain; do not claim cross-toolchain or macOS 14 coverage from that evidence. Keep Valkey 9.1.3 work behind the owner decision above.
3. **Continue Herd replacement acceptance** — choose the next safe user-facing gap from `docs/ARCHITECTURE.md` and `.audit/project-service-environments.todo.md`; state observable criteria before implementation. The full adoption-to-working-site installed-app journey and remaining data-safe maintenance/recovery acceptance are still open.

Do not process the whole list in one unattended run unless the owner names that scope. Stop at the requested shift size or when a product decision is required.
