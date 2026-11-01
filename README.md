# Vaelen

A native Apple Silicon macOS development environment for PHP projects, local sites, mail, logs, databases, and services.

## Development direction

- [Product design and UI behavior](design.md)
- [Architecture](architecture.md)
- [Herd feature comparison and recommendations](docs/features.md)
- [Next development increment](docs/NEXT-PLAN.md)
- [Current handoff](docs/HANDOFF.md)
- [Development workflow](docs/WORKFLOW.md)

Existing features include local sites, PHP/Node selection, project configuration, MySQL, PostgreSQL, Valkey, Mailpit, and managed service logs. The new Mail/Logs/Databases workspace is planned; see the feature inventory for current limitations.

## Build

The package currently declares macOS 14 and Swift tools 6.4. Use full Xcode for the native app.

```sh
./Scripts/prepare-bundled-php
swift build
xcodebuild -project App/Vaelen/Vaelen.xcodeproj -scheme Vaelen -configuration Debug build
```

Pinned PHP binaries are generated and ignored. [Bundled runtime setup](Distribution/PHP/README.md) documents offline preparation. Build output and verification artifacts are disposable.

Core owns runtime state; the app and `val` CLI share its typed IPC interface. Installed data lives under `~/Library/Application Support/Vaelen/` and must survive development cleanup.

[Installed CLI](docs/installed-cli.md) and [PHP shell integration](docs/php-shell-integration.md) cover optional setup. Do not run installation/update scripts merely to inspect or build the source.
