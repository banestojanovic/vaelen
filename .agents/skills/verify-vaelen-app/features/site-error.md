# Site error

## Journey

Open Settings → Projects and select a linked project with a configured route. The overview checks the last 200 Caddy log lines and shows the newest `level=error`, `logger=http.log.error` record whose `request.host` exactly matches one of that project's current hostnames. Use Refresh to read the bounded tail again.

## Fixture guidance

Use a private support root and disposable project route. Add JSON Caddy records for the project's host, a different host, an informational record, and an error without a request host. Confirm only exact-host error records can appear and that the newest matching record is shown. Confirm a missing/unreadable Caddy log produces a read error.

## Limits

This does not prove PHP-FPM application errors are captured or attributed to a project. FPM is shared by PHP version and its log entries have no dependable project identity. Caddy records without an exact request host are excluded. A host match refers to the project's current hostname and can include historical records from before route reassignment.
