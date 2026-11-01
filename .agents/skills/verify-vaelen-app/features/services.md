# Services inventory

## Sub-features

- Browse the Installed and Available package tabs.
- Inspect service status and available controls.
- Open managed service logs before using the page-level refresh action.
- Inspect the Service Logs window with a managed log or a selected project's application log.
- Inspect contextual **More** menus for package removal.
- Inspect Meilisearch as an available and installed package, including its Laravel Scout connection snippet.
- Inspect MariaDB as an available and installed package, including its localhost connection details and Laravel `DB_CONNECTION=mysql` snippet.
- Inspect MinIO as an available and installed package, including its source-build warning, localhost S3 and console endpoints, credentials, and Laravel S3 settings.
- Inspect Typesense as an available and installed package, including its verified Apple silicon release, localhost endpoint, generated API key, and Laravel Scout settings.
- Inspect MongoDB as an available and installed package, including its verified Apple silicon release, localhost endpoint, copyable MongoDB URI, and retained database files.

## How to get to it (user POV)

Open Vaelen Settings and choose **Services** in the Workspace section.

## Driving it with CUA

Launch the isolated Debug fixture with `--settings-fixture=partial --settings-page=services`. Capture the initial page, switch between **Installed** and **Available**, and capture each resulting state. Do not activate install/remove/start/stop controls. Require the Services header and the fixture marker in each capture.

To inspect a failed-removal error, launch with `VAELEN_SETTINGS_FIXTURE=remove-failed VAELEN_SETTINGS_PAGE=services`. In this isolated fixture, choose the MySQL **More** menu, **Remove MySQL Package…**, then **Remove Package**. The fixture guard returns an in-memory failure without calling Core. Capture the before and after states; scroll the MySQL details pane to the bottom to see the red error banner and confirm MySQL remains listed.

For Meilisearch inventory presentation, launch `partial` and inspect the Services page, switch to **Available**, and choose **Meilisearch**. Confirm the pinned MIT community package, localhost endpoint, install action, and Scout `.env` values. After cleanup, launch `all-installed` and choose **Meilisearch** under Installed. Confirm the stopped state, start action, and that index data is described as retained when the package is removed.

For MariaDB inventory presentation, launch `partial`, switch to **Available**, and choose **MariaDB**. Confirm version `11.8.9`, Apple silicon/macOS 15 support, `127.0.0.1:3307`, retained Vaelen-managed data, and the install action. After cleanup, launch `all-installed` and choose **MariaDB** under Installed. Confirm the stopped state, Start and More controls, `DB_CONNECTION=mysql`, `DB_HOST=127.0.0.1`, and `DB_PORT=3307`. Do not activate install, remove, start, or stop controls; the fixture presents in-memory observations only.

For MinIO inventory presentation, launch `partial` and choose **MinIO** under Available. Confirm the pinned source-build description, archived Community warning, localhost ports `9000` and `9001`, and Build action. After cleanup, launch `all-installed` and choose **MinIO** under Installed. Confirm the stopped state, Start and More controls, generated fixture credentials, Laravel S3 environment settings, and that data and credentials remain after package removal. Do not activate install, remove, start, stop, or clipboard controls; the fixture presents in-memory observations only.

For Typesense inventory presentation, launch `partial` and choose **Typesense** under Available. Confirm version `30.2`, GPL-3.0 license, the `127.0.0.1:8108` endpoint, retained index data, and Install action. After cleanup, launch `all-installed` and choose **Typesense** under Installed. Confirm stopped state, Start and More controls, generated fixture API key, Laravel Scout environment settings, and that index data and the API key remain after package removal. Do not activate install, remove, start, stop, or clipboard controls; the fixture presents in-memory observations only.

For MongoDB inventory presentation, launch `partial` and choose **MongoDB** under Available. Confirm version `8.0.34`, SSPL-1.0 license, Apple silicon/macOS 14 support, `mongodb://127.0.0.1:27017`, retained database files, and Install action. After cleanup, launch `all-installed` and choose **MongoDB** under Installed. Confirm stopped state, Start and More controls, the `MONGODB_URI` snippet, and Copy MongoDB URI action. Do not activate install, remove, start, stop, or clipboard controls; the fixture presents in-memory observations only.

## Gotchas

The `partial` and `all-installed` models are simulated. These actions do not prove Core inventory, service health, install/remove behavior, or log delivery. MinIO fixture credentials and Typesense API keys are synthetic and do not prove credential persistence or service requests. MongoDB's fixture URI does not prove that MongoDB is installed or accepting wire-protocol requests. Refresh is now a single page-level action shared by service inventory and status reads; the DNS/Ports diagnostic detail is available through row help. Use the CLI/Core skill for isolated production-entry checks.

## Logs window

Open the window with **View Logs** from Services. Choose a Laravel project and confirm its `storage/logs/*.log` files appear beside the managed service logs. Search for a known message, expand its stack trace, copy the entry, pause Follow, then use **Reveal in Finder**. Use **Add Log File** to select another `.log` file inside the chosen project and confirm Core accepts it. A file outside the project or a traversal path must be rejected.

The project source and parser are Core-backed; Settings fixtures do not provide project log data. Focused `CoreLogCatalogTests`, `ManagedLogViewerModelTests`, protocol round trips, and `LogsIPCIntegrationTests` cover source discovery, parsing, request decoding, project confinement, and bounded reads. They do not replace a live native window journey with a disposable Laravel project.
