# Vaelen architecture

## Scope and sources of truth

Vaelen is a native macOS PHP development environment focused on Apple Silicon. The current package declares macOS 14 and Swift tools 6.4; these existing build requirements do not create an additional compatibility project. The bundled PHP descriptor and service-package lock already target arm64.

[design.md](design.md) owns the intended experience. [Feature comparison](docs/features.md) distinguishes current implementation from proposals. [Development order](docs/NEXT-PLAN.md) owns the next bounded increment. This document owns technical boundaries.

## Existing structure

| Layer | Location | Responsibility |
|---|---|---|
| Native interface | `App/Vaelen/Vaelen` | SwiftUI workspace, menu bar, Settings, presentation and user actions |
| CLI | `Sources/VaelenCLI` | Terminal access to the same project/runtime operations |
| IPC | `Sources/VaelenIPC` | Typed requests/responses and local transport |
| Core | `Sources/VaelenCore` | Project state, runtime selection, modules, lifecycle, routing, service data |
| Daemon host | `Sources/VaelenDaemon`, `Sources/VaelenDaemonSupport` | Core process and request dispatch |
| DNS/helper | `Sources/VaelenDNS*`, `Sources/VaelenPrivilegedHelper` | Local DNS and narrowly scoped system operations |

Keep this structure. New screens reuse existing Core operations. Avoid another daemon, generic plugin framework, replacement persistence layer, or orchestration adapter to deliver an inbox or log viewer.

## State and lifecycle

Core is authoritative for project/runtime state. GUI and CLI consume the same typed inventory and report observed health separately from requested intent. SQLite and the existing project declarations remain in place; retain compatibility with existing data and pending operations. Do not remove migrations or recovery paths merely because their audit documents were removed.

Managed state lives under `~/Library/Application Support/Vaelen/`. Generated repository builds are disposable; installed app state, project files, databases, credentials, certificates, and pending recovery data are not build output.

Installation, configuration, starting, and healthy operation are distinct. Stop only exact owned processes. Shared service claims survive while another owner still needs them. Uninstalling binaries must preserve user data. Existing backup/update/recovery operations remain available as advanced features.

## Runtime modules

Native Caddy/PHP-FPM provide local sites; PHP and Node selection are project-aware. Existing service implementations include MySQL, PostgreSQL, Valkey, and Mailpit. A type or enum case for a service does not establish a supported runtime.

Modules own tool-specific installation, arguments, health, endpoints, and service data. Core supplies common process, package, project, persistence, and ownership facilities. Reuse those facilities when adding a search engine or command runner.

Local hostnames, HTTPS trust, and standard ports use the existing capability/helper boundary and explicit user actions. Feature development uses disposable fixtures rather than changing shared machine settings to make a test pass.

## Workspace interface

Add a normal SwiftUI workspace scene alongside the existing menu bar and Settings scenes. Share `AppModel`/Core connection rather than making a separate state owner. Keep selection, search, follow mode, and other view state local to the appropriate screen. Extract models only when a screen needs independent loading/cancellation or its size warrants it.

Mail, Logs, and Databases should be navigable destinations, not additional giant Settings forms. Place recovery digests and journal phases in advanced details; everyday controls use service names, project names, status, and next actions.

## Mail integration

First reuse `MailpitModule` and its managed local HTTP endpoint in a `WKWebView`, with an external-browser fallback. Validate the managed endpoint and confine in-app navigation to it; open external destinations deliberately. Share service status/control through Core. A native inbox, if justified later, uses a bounded Mailpit API adapter with cancellation and stable message identity. Do not build another SMTP server.

Mailpit remains the message store. Project attribution must be explicit and truthful. The first version may show the shared inbox; dedicated project instances require runtime support before project-only filtering is promised.

## Log integration

Extend `CoreLogCatalog` and `ManagedLogsWindow` rather than introducing a second log subsystem. Core validates source access and returns bounded content; the view owns display filtering and follow state. Add project log registration through selected project roots/files. Do not expose unrestricted arbitrary filesystem reads through IPC.

Use bounded incremental reads, rotation/truncation detection, cancellation, and a capped in-memory buffer. A paused view retains its content. Parsing enriches raw lines without discarding unfamiliar formats. PostgreSQL/Valkey instance logs need catalog entries; the current catalog primarily covers Caddy, MySQL, Mailpit, and PHP-FPM.

## Database integration

Extend `DatabaseViewerIntegration` using exact bound instance identities and connection details from Core. The current project action is MySQL/TablePlus-specific. Add PostgreSQL support and explicit client availability before introducing embedded browsing.

An optional future browser uses per-engine adapters, pagination, bounded query results, cancellation, and deliberate execution. It must not become a new source of service configuration. Reuse existing service backup and restore operations.

## Project command integration

Use existing owned-child process facilities with project working directories and selected runtimes. Each command has explicit intent, output, exit status, and stop behavior. Do not reuse global service intent for arbitrary project commands. New restart recovery is introduced only if the product requires commands to survive Core restarts.

## Integration and change discipline

Prefer an existing dependency or mature upstream tool for mail, search, and tunnels. Add dependencies only for a concrete feature. Preserve notices and package integrity checks required by distributed runtimes. These are normal implementation constraints, not feature-roadmap gates.

Historical ADRs under `docs/adr/` retain useful implementation decisions. This document and the product design govern new direction; historical milestones and audit completion predicates do not define product scope.

For each increment, check its actual UI journey and affected Core behavior. Use one fresh independent reviewer for changes to persistent data, process ownership, privileged operations, or subtle concurrency. Keep ordinary UI work to a focused implementation and self-review.
