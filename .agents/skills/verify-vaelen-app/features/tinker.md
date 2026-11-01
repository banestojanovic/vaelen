# Tinker

## How to get to it

Open Settings → Projects, select a linked Laravel project, and choose **Tinker** in Project actions.

## Driving it with CUA

Use an isolated Debug support root with one disposable Laravel project linked through Core and an eligible private PHP package. Capture the project overview and PHP selection. Choose **Tinker**, then confirm Terminal opens in the selected project and runs its Artisan entry point with `tinker` using the resolved PHP executable.

The CLI equivalent is `val tinker [project]`. It uses the same Core PHP resolver and opens the command in Terminal.

## Gotchas

The project path and PHP version are selected by Core. The launcher writes a short-lived executable command file under the system temporary directory so Terminal can start in the project root. A fixture Artisan script can confirm arguments and working directory; it does not prove a real Laravel Tinker REPL. Terminal accessibility may be unavailable to the CUA driver even when Vaelen can launch it.
