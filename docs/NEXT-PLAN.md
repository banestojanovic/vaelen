# Development plan

Goal: the everyday features of Herd 2 that a PHP/Laravel developer actually uses, as a native Apple Silicon app. No AI, Studio, Forge, Cloud, MCP, or release/audit work. Read [features.md](features.md) for the Herd comparison, [design.md](../design.md) for UX, [architecture.md](../architecture.md) for boundaries.

Each item below is one bounded `/goal`. Do them in order. Each ends with: UI journey verified on disposable data, focused tests, `Scripts/test.sh`, `git diff --check`, self-review, one commit, handoff updated. Budget: one to three days each. If an item grows past that, cut scope, do not extend it.

## Step 0: Freeze and trim the Valkey/recovery work (do first, one session)

About 2k source and 2.7k test lines, plus scripts, went into Valkey update, RDB recovery, project rebind, and manifest editing. Herd needs start/stop/status/data-dir for a cache.

1. Commit the current tree as-is on a branch `archive/valkey-recovery` (local only, never push). Then return to `dev`.
2. On `dev`, delete: `ValkeyUpdateOperation`, `ValkeyRDBRecoveryOperation`, `ValkeyProjectRebind`, `ProjectValkeyManifestEditor`, `ProjectValkeyManifestFile`, `ValkeyUpdateOutput` (CLI), their tests, the `valkey-project-rebind*` scripts, the `Vaelen-LiveBackupAcceptance` scheme, and the CLI/IPC/Settings entry points that reach them.
3. Keep: Valkey install/start/stop/status/logs/port, project binding to `REDIS_*`, and the simple stopped-service data backup if MySQL/PostgreSQL share it.
4. Delete `Scripts/tests/*` bash contract tests and `.agents/skills/*` recipes that cover only removed behavior. Keep `Scripts/test.sh`.
5. Add `.idea/` to `.gitignore`. Commit `.claude/rules/`.
6. Done when the build and `Scripts/test.sh` pass and net lines removed are reported.

## Step 1: Workspace window and Mail

Add a SwiftUI workspace window (sidebar: Projects, Mail; grow later) next to the menu bar and Settings. Mail shows the managed Mailpit UI in a `WKWebView` confined to the managed endpoint, with Start when stopped, copyable SMTP settings and the `.env` snippet, an empty state, and a browser fallback.

Done when: a user starts Mailpit, copies settings, sends a test mail from a disposable PHP script, and reads it in Vaelen without a terminal.

## Step 2: Logs

Extend `CoreLogCatalog` and `ManagedLogsWindow`: search, Follow/Pause, copy, Reveal in Finder, and a project log source picker defaulting to `storage/logs/*.log` for Laravel. Parse Laravel entries into level, message, and collapsible stack trace; keep unparsed lines raw. Add PostgreSQL and Valkey log entries. Handle rotation and large files with bounded incremental reads.

Done when: a disposable Laravel app logs an error and the user finds it by project and text, pauses, and copies the trace.

## Step 3: Project dev processes

Per project cards for Vite (`npm run dev`), queue worker (`artisan queue:work`), and optionally `artisan pail`: Start, Stop, live output, exit status. Use the project's selected PHP and Node, run as owned children of Core, stop on project stop. No restart-survival.

Done when: Start Vite and a queue worker from the UI, see output, kill one externally and see the failure state.

## Step 4: Databases per project

Project database card from `.env`/bindings: driver, host, port, database, user, Copy Connection URL, Open in client (TablePlus first; add Sequel Ace and DBngin-free fallbacks only if installed). Extend from MySQL to PostgreSQL and named instances. Add Create Database, List, and Switch (`DB_DATABASE`) actions with explicit confirmation before any `.env` write. Show why an action is unavailable.

Done when: both a MySQL and a PostgreSQL project open in a client with the right credentials, and a new database can be created and selected from the UI.

## Step 5: Quick wins (each half a day, any order)

- Proxies: `name.test` to an upstream URL (Reverb, Docker) via Caddy; list and remove.
- Tinker: button and `vaelen tinker` that runs `artisan tinker` in Terminal with the project PHP.
- Site error: show the last PHP error from the PHP-FPM/Caddy logs in the project overview.
- `.env` viewer/editor for a project with `.env.example` diff, preserving comments and order.
- Open Site, Open Editor, Open Terminal at project root from the menu bar and workspace.
- Present Valkey as "Redis (Valkey)" in the service picker.

## Step 6: Services and sharing, by demand

Pick one at a time, only after steps 1 to 5 are used. Completed: Meilisearch (Laravel Scout default), MariaDB, MinIO, Typesense, MongoDB, Cloudflare Quick Tunnel sharing with Copy URL and Stop, Xdebug on/off per PHP version, Composer-managed Laravel new-project wizard. No further Step 6 item is scheduled; branch workspaces with database copy only if requested.

## Explicitly out of scope

AI, Studio, MCP, Forge, Laravel Cloud, Insights/N+1 analysis, dump server, licensing, Sparkle-style release pipeline, exhaustive compatibility matrices, new recovery/journal/claim machinery.
