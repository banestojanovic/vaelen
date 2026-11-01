# Laravel Tinker

## Command

`val tinker [project]` opens Terminal in a linked Laravel project and runs `artisan tinker` with the PHP executable selected by Core for that project. Without a project selector, the current directory must resolve to one linked project. The project must contain a readable `artisan` file.

## Verification

Use a private Core support root, a disposable linked Laravel fixture, and a valid disposable PHP package manifest pointing to the pinned bundled runtime. Invoke the actual `val tinker <project>` child and confirm Terminal receives the project working directory, resolved PHP path, `artisan`, and `tinker` arguments. A fixture Artisan script may print those facts and exit; it does not prove Composer dependencies, framework boot, or a real Tinker REPL.

The app's Projects action follows the same Core resolver and launcher. Native CUA should confirm the button appears and Terminal is opened. If Computer Use cannot attach to Terminal, record that observation boundary instead of using another UI automation tool.
