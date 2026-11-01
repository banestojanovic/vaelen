# Enable Xdebug per PHP version

The PHP Settings page shows an Xdebug switch for each installed runtime. Enabling it builds a PHP CLI and PHP-FPM pair with the matching Xdebug extension on first use, then persists the enabled state for that exact version. PHP starts Xdebug in debug mode when a request carries a trigger. Disabling it restarts a running FPM with the original package binary and removes the Xdebug settings from the CLI and FPM INI files.

## Checks

Run the focused PHP module and IPC protocol checks with:

```bash
Scripts/test.sh --skip-update --disable-automatic-resolution --filter PHPModuleTests
Scripts/test.sh --skip-update --disable-automatic-resolution --filter PHPConfigurationRequestsAndResponsesRoundTrip
```

The `PHPShellIntegrationTests` suite also checks that the resolver-provided Xdebug CLI path still selects the version-specific `cli.ini`. The shell reads `PHP_VERSION` from the selected binary because an enabled variant lives under its private build directory. PHP resolution returns that same INI path so shell commands and Tinker both load the Xdebug directive. The existing PHP Settings fixture verifies the page and runtime cards only. Its operations are simulated, so do not toggle Xdebug and describe that as a build or persistence check. The successful 8.5.9 build in `artifacts/verification/xdebug-build-20261101/result.txt` is a separate StaticPHP proof using the same requested CLI, FPM, and Xdebug build configuration. It verifies that the extension loads in both SAPIs; it does not execute Vaelen's packaged builder, toggle, saved setting, or FPM restart.

## Limits

Core's package-operation lock serializes the Xdebug build and FPM restart against other PHP package changes. Shutdown terminates the owned build process and its descendants. The UI fixture does not exercise that lifecycle or mutate a PHP package.
