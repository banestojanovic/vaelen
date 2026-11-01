# PHP runtimes

## Sub-features

- Browse installed and available PHP runtimes.
- Inspect runtime configuration and default selection.
- Review update status using the [official release and package notice journey](php-update.md).
- Inspect the separate project-default row and grouped secondary removal action.

## How to get to it (user POV)

Open Vaelen Settings and choose **PHP** under Development.

When the trusted PHP catalog reports an installable update, the menu bar popover also shows a compact **PHP update available** card with the installed and target patch versions. Its **Update** button uses the existing PHP update operation and stays disabled while a PHP request is in flight. The card is absent when there is no installable update. This is an in-app popover prompt and does not request notification permission.

Each installed PHP version also has an **Xdebug** switch. The first enable builds matching PHP CLI, PHP-FPM, and Xdebug binaries for that exact runtime; later enables reuse the saved build. Debug mode starts on trigger, and disabling switches back to the original PHP binaries. The switch is guarded in the `php-settings` fixture and must not be clicked during its rendering-only journey.

## Driving it with CUA

Launch the `php-settings` Debug fixture on Services, capture the before state, choose **PHP** in the sidebar, and capture the resulting page. Require the PHP page header, versions `8.3.22`, `8.4.23`, and `8.5.0`, and the `php-settings` fixture marker. Do not use mutation controls.

For the Settings update action, launch `--settings-fixture=php-update-review --settings-page=php`, select PHP 8.4.24, and choose **Update**. Confirm that 8.4.24 is replaced by 8.4.27 and retains the source runtime's default, running, and settings state; the separate 8.4.9 runtime remains installed. This confirms the Settings action uses the selected 8.4.24 source even though the menu representative is 8.4.9. For the menu bar prompt, launch a fresh fixture and inspect **StatusView**. The synthetic catalog should first show **PHP update available**, `8.5.0 → 8.5.1`, and an **Update** action. After that update succeeds, the card should show the remaining `8.4.9 → 8.4.27` update. In Settings, confirm that 8.5.1 replaced 8.5.0 and that 8.4.24 remains the current default and running. `php-settings` provides the no-update case and should not show the card. The update-review fixture routes the action through the fixture-only `updatePHP` simulation; it transfers the source runtime's settings and default/running state to its replacement. It does not install a package or prove live Core behavior. In production, the card appears only when the verified catalog has a newer installable patch. The current live provider may not have prepared binaries for a version such as `8.4.27`, so the fixture does not imply that this version is available in production.

## Gotchas

The paths and runtime state are synthetic and use `/fixture/...`. Update/install/remove actions are guarded in fixture mode. A visible configuration does not prove a PHP binary was installed, configuration was persisted, or FPM was restarted.
