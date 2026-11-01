# Vaelen product design

Vaelen is a native Apple Silicon macOS app for running PHP projects and inspecting the things developers use every day: sites, mail, logs, databases, caches, and background tasks.

## Product direction

Build on the working environment. Make each new capability useful from the interface. Herd is a source of product ideas; copying its command names, internal implementation, AI product, or release process is not a completion requirement.

The authoritative order is in `docs/NEXT-PLAN.md`: trim Valkey recovery code, then **Mail → Logs → project dev processes → Databases → quick wins**. The section headings below name features, not final order. These are proposed increments, not claims that their redesigned interfaces already exist. The menu bar remains the quick control surface. A normal resizable workspace window holds richer tools; Settings holds preferences and runtime installation/configuration.

## Navigation

Workspace sidebar: Projects, Mail, Logs, Databases, Services. Remember the selected project and each tool's filter independently. Provide an All Projects option where the data supports it. Show which project or service owns the current content.

The menu bar offers recent projects, Open Site, Open Editor, Start/Stop, Mail, Logs, and Open Vaelen. Keep dense diagnostics and maintenance history out of the primary menu. Existing Settings controls remain available while their everyday actions move into the workspace.

Use system typography, semantic colors, keyboard navigation, accessible labels, light/dark appearance, selectable text, and standard macOS window behavior. Use textual status beside color. Every async action has progress, success, and an actionable failure. Empty states explain the next useful action. Keep selection and scroll position stable during refresh.

## Projects

A project overview shows name, local URL, framework, PHP and Node versions, and service readiness. Primary actions: Open Site, Open Editor, Start/Stop. Secondary actions open Mail, Logs, Database, Terminal, and project settings.

Adding an existing folder detects the framework and proposes versions, document root, and services. Show a short editable summary before applying. Explain conflicts in user language. Changes to project configuration require a visible action; do not silently rewrite `.env`. Offer copyable configuration values.

Version selection shows inherited versus project-specific choices. Running status means the relevant runtime is healthy, with a useful explanation when the site cannot be opened.

## Mail — first increment

Use the existing Mailpit runtime. The first slice is a Mail workspace destination that opens the managed inbox inside Vaelen, with an external-browser fallback and copyable SMTP settings. Reuse Mailpit's working mail interface before building a custom client.

A later native layout has mailbox/service selection, searchable message list, and message detail with HTML, text, headers, recipients, and attachments. Include refresh, unread counts, and explicit delete actions. This is a local development inbox, not an account-based email client.

A shared SMTP inbox must be labeled Shared; do not infer project ownership from recipient addresses. Project filtering requires reliable attribution or a separate explicitly bound Mailpit instance. HTML previews disable scripts and remote resource loading by default in a custom native renderer. Preserve links/attachments through deliberate user actions.

**First-slice outcome:** start Mailpit from the UI, copy its SMTP settings, send a test email from a disposable app, and inspect its body in Vaelen without finding a port or opening a terminal. A stopped service offers Start; an empty inbox offers setup instructions.

## Logs — second increment

Build on the existing bounded managed-service viewer. Add search, severity filters when parsing supports them, Follow/Pause, timestamps, copy, and Reveal in Finder. Keep raw content available when a line cannot be parsed. Highlight errors without making the entire view visually noisy.

Add project application logs through framework discovery plus an explicit file selector. Laravel's `storage/logs` is a candidate, not a universal assumption. Let users choose sources; distinguish application logs from server/service logs. Group stack traces, make file references openable in the configured editor, and preserve the selected event during live updates.

**Outcome:** cause a disposable Laravel app to log an error, find it by project and search text, pause the stream, copy the stack trace, and navigate to its source. Rotation, missing files, and very large logs remain responsive and understandable.

## Databases — third increment

Use existing MySQL and PostgreSQL service instances. Present project bindings, service/version, endpoint, readiness, Copy Connection, and Open in Database Client. Extend the current MySQL/TablePlus integration to PostgreSQL and named instances. Display why an action is unavailable and offer the appropriate next action. Credentials are revealed or copied deliberately.

A later lightweight browser can offer schema/table navigation, paginated read-only rows, and explicit query execution. Do not make a full SQL editor a prerequisite for useful database integration. Keep backup/restore under service details as advanced actions; retain existing data protection.

Valkey is a cache service, not a SQL database. Give it connection details and a later key browser with explicit edit/delete actions.

**Outcome:** select a project's actual MySQL or PostgreSQL instance, copy accurate connection values, open it in an installed compatible client, and return to Vaelen. No default-instance guessing.

## Project commands — fourth increment

Provide explicit Start/Stop/Restart and output for Vite, queue workers, and project-defined commands. Show the command and working folder before first execution. Use the selected project's PHP/Node. Starting a site must not silently execute arbitrary project scripts.

**Outcome:** start Vite and a queue worker from the project screen, inspect output, stop them, and see a useful error after a failed command.

## Later product ideas

Optional dump/query inspector; Tinker and Xdebug setup; Typesense/Meilisearch; temporary public sharing with a visible Stop action; branch workspaces with separate domains and optional database copies. Rank these after everyday Mail, Logs, and Databases work well.

AI Studio and cloud deployment are deferred product choices. They do not block local environment features.

## Completion rule

Each feature is complete when a user can find it, finish its main task through the UI, understand empty/stopped/error states, and use it on Apple Silicon. Validate that concrete journey with disposable data. Backend presence alone does not establish UI quality. Avoid expanding a feature into unrelated release or audit work.
