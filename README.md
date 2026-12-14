# Vaelen

Vaelen is a native macOS development environment for PHP, Rust and Go web projects on Apple Silicon. It runs local sites with HTTPS, switches PHP and Node versions per project, and manages MySQL, PostgreSQL, Valkey, Mailpit and service logs from a menu-bar app and the `val` command-line tool.

## Requirements

- An Apple Silicon Mac running macOS 14 or later
- Xcode with Swift 6.4 or later

## Build

```sh
./Scripts/prepare-bundled-php
swift build
xcodebuild -project App/Vaelen/Vaelen.xcodeproj -scheme Vaelen -configuration Debug build
```

`prepare-bundled-php` materializes the pinned PHP runtime that the package bundles. The binaries are generated and ignored by Git. With the archives already cached, pass `--offline` to prepare without network access. [PHP distribution](Distribution/PHP/README.md) describes where PHP packages come from.

To sign the app, select your own development team in Xcode.

## Test

```sh
./Scripts/test.sh
```

Pass `--filter <SuiteOrTest>` to run a subset. Tests that need real service packages skip unless their package root is supplied through the `VAELEN_TEST_*_PACKAGE_ROOT` environment variables.

## Architecture

- `Sources/VaelenCore` owns runtime state: projects, PHP, services, routing, certificates and logs.
- `Sources/VaelenDaemon` (`vaelend`) is the Core process. The app and the CLI talk to it over a typed IPC interface in `Sources/VaelenIPC`.
- `Sources/VaelenCLI` is the `val` command-line tool.
- `Sources/VaelenDNS` answers local development domains.
- `Sources/VaelenPrivilegedHelper` performs the few operations that need administrator rights, after explicit consent.
- `App/Vaelen` is the SwiftUI menu-bar and Settings app.

Installed data lives under `~/Library/Application Support/Vaelen/`.

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request, and follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## License

Vaelen is released under the [MIT License](LICENSE). Bundled third-party components keep their own licenses, which ship beside them.
