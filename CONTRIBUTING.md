# Contributing to Vaelen

Thank you for helping improve Vaelen. This guide covers how to build the project, run the tests and propose a change.

## Before you start

- For anything larger than a small fix, open an issue first so we can agree on the approach before you write code.
- Search existing issues and pull requests to avoid duplicate work.
- Report security vulnerabilities privately, as described in [SECURITY.md](SECURITY.md), never in a public issue.

## Set up

You need an Apple Silicon Mac with macOS 14 or later and Xcode with Swift 6.4 or later.

```sh
git clone https://github.com/<your-username>/vaelen.git
cd vaelen
git remote add upstream https://github.com/banestojanovic/vaelen.git
./Scripts/prepare-bundled-php
swift build
```

Build the app with Xcode by opening `App/Vaelen/Vaelen.xcodeproj` and running the `Vaelen` scheme. Select your own development team for signing.

## Test

```sh
./Scripts/test.sh
```

Run a subset while you work:

```sh
./Scripts/test.sh --filter <SuiteOrTest>
```

Tests use disposable temporary directories. Never point a test at your real `~/Library/Application Support/Vaelen` data.

## Code style

- Follow the existing structure and naming of the area you change.
- Do not add source-code comments. Express intent through clear names, types and small functions.
- Keep changes focused. Separate refactoring from behaviour changes.
- Vaelen changes system state only through an explicit, user-facing action. Do not add code that silently rewrites project files, global services, certificates, DNS or firewall rules.

## Propose a change

1. Fork the repository and create a branch from `main` with a descriptive name, such as `fix/php-version-switch`.
2. Make your change with tests that cover it.
3. Run `./Scripts/test.sh` and make sure it passes.
4. Keep your branch up to date with `upstream/main`.
5. Open a pull request against `main` and fill in the template. Describe what changed, why, and how you verified it. Include screenshots for visible UI changes.

Continuous integration must pass, and a maintainer must approve the pull request before it is merged. Pull requests are squash-merged, so the title becomes the commit message on `main`: write it as a short imperative sentence.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
