# Vaelen agent instructions

At task start, inspect `git status`, read the Current block and Next line in `docs/HANDOFF.md`, this file, and only the relevant item in `docs/NEXT-PLAN.md`. Read the matching architecture section or skill only when the task touches it. `design.md` owns the user experience; `architecture.md` owns technical boundaries. Prioritize usable features and native UI/UX; release audits are not feature-parity prerequisites. Preserve unrelated user changes; stage only files belonging to the task.

Do not add source-code comments. Use clear names, types, and structure to express behavior. Preserve directives required for compilation or tool execution, such as Swift tools-version declarations and shebangs. Markdown documentation remains available for product contracts and workflows.

Use one bounded deliverable per native `/goal <objective>` in Claude Code or Codex. Goal usage accumulates across continuations, so do not use one Goal for a roadmap or multi-day queue. Continue through compaction only while that deliverable remains unfinished; after completion, begin the next independent item in a fresh conversation using the short handoff. Follow `docs/WORKFLOW.md`; leave cumulative Goal budgets unset unless the owner asks for one.

## Execution

Use the workflow in `docs/WORKFLOW.md`. One writer per checkout; do routine work in the current context. Do not fan out work or create explorer/verification agents automatically. A feature, refactor, or bounded bug fix gets one focused loop and self-review. Use exactly one fresh, read-only independent reviewer only for risky persistence, migration, recovery, export, process ownership, privileged system changes, or subtle concurrency work. Multiple reviewers are an exceptional measure for a genuinely complex integration or major bottleneck; explain the concrete reason first.

Never push, release, sign, modify credentials, or make privileged changes unless the user authorized that action. Do not run installed-app mutation helpers without a task that authorizes those effects. Preserve project data and user changes. Tests and verification use disposable fixtures. Do not clean unknown temporary or harness paths without inspecting their contents and ownership first.

## Scope discipline

The product goal is Herd 2 parity for everyday developer features, without AI. The ordered work is in `docs/NEXT-PLAN.md`; take the first unfinished step and nothing else. Do not add recovery, journal, claim, digest, migration, or audit machinery, new bash contract-test suites, or new planning documents. If a feature needs persistence beyond a simple setting, use the existing store plainly. Prefer deleting code to guarding it. Each step must show a working UI journey, not only passing tests. `docs/adr/` is historical; do not extend it.

## Vaelen verification

- Run focused Swift tests through `Scripts/test.sh --skip-update --disable-automatic-resolution --filter <SuiteOrTest>`.
- Run `Scripts/test.sh` once before each code commit. The wrapper keeps successful output quiet and retains failure logs under `.audit/test-failures/`.
- Use `.agents/skills/verify-vaelen/SKILL.md` and its affected feature recipe for bounded CLI/Core changes. Retain evidence and state simulated or unverified boundaries.
- For native app UI changes, use `.agents/skills/verify-vaelen-app/SKILL.md` with isolated Debug fixtures. For DNS lifecycle changes, use `.agents/skills/verify-dns-lifecycle/SKILL.md`.
- Run `git diff --check` and review the complete task diff before committing. A green test or build proves only the exercised behavior.

## Product and data guardrails

Vaelen is a native macOS PHP development environment and project runtime. Keep macOS conventions, reversible operations, clear ownership, and explicit consent for project or system changes. Do not rewrite project files, alter global services, trust certificates, DNS, firewall rules, ports, or installed app state without the feature's explicit user-facing action and authorized verification. Prefer exact identities and ownership checks; failed cleanup or recovery must preserve uncertain state.
