# Development workflow

Start with `git status`, the short handoff, and the selected plan item. Preserve unrelated edits. Use one writer per checkout. Read `design.md` for the experience and `architecture.md` for boundaries.

## Feature loop

1. Name the user task and its visible completion criteria.
2. Reuse the existing runtime/Core implementation and deliver one bounded UI increment.
3. Check the actual user journey with disposable data, including empty, stopped, and error states.
4. Run affected tests through `Scripts/test.sh --skip-update --disable-automatic-resolution --filter <SuiteOrTest>`. Before a code commit, run `Scripts/test.sh` once and `git diff --check`. Documentation-only work needs link/diff checks, not runtime suites.
5. Self-review. Obtain one fresh read-only Sol review only for risky persistence, recovery, process ownership, privileged operations, project file writes, or subtle concurrency changes.
6. Update the short handoff with the result and next feature increment. Commit only task files when a commit is requested; never push or release without authorization.

Use the existing verification skills only for the affected behavior. Keep evidence small and temporary by default; retain focused failure information when it helps the next action. Generated output belongs in ignored `.audit/` and `artifacts/`, not in the product roadmap or repository history.

Do not turn a feature into a release audit, introduce panels for ordinary work, or require exhaustive compatibility work to add a UI tool. Keep necessary data protection in the implementation. Host settings and installed state change only through authorized product actions.

## Model routing

Luna: scoped feature/refactor implementation. Terra: scoped bug fixes and ordinary explanation. Sol: architecture, difficult correctness/performance work, and independent risky-change review. Use the project's pstack Codex mapping when delegation is explicitly needed. Routine work stays in the current context.

Native Goals, when requested, cover one bounded deliverable and have no cumulative budget unless the owner supplies one.
