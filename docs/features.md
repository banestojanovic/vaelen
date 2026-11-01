# Herd 2 parity: what users need

Checked 2026-10-30 against Herd 2.0.3 (its `herd list` commands and bundle) and Vaelen source. Status is from reading code, not from running the app. Priority maps to `NEXT-PLAN.md` steps.

| Herd capability | Vaelen | Priority |
|---|---|---|
| Sites: park/link, `.test`, HTTPS, per-site PHP and Node | Have | Maintain |
| Composer with site PHP | New Laravel project wizard uses Core-resolved PHP and Composer, then links the project | Step 6; disposable live journey at `artifacts/verification/laravel-wizard-20261101/result.txt` |
| Mail inbox (Mailpit-like, SMTP config, attachments, links) | Runtime only, no in-app UI | Step 1 |
| Log viewer for `storage/logs`, parsed traces | Service logs only | Step 2 |
| Dev processes: Vite, queue, Pail, `artisan dev` | Missing | Step 3 |
| Database from `.env`: open in client, connection, create, list, switch | MySQL/TablePlus only | Step 4 |
| MySQL, PostgreSQL, Redis-compatible | Have (Valkey as Redis) | Step 0, 5 |
| Nginx-style proxies (Reverb, Docker) | Missing | Step 5 |
| Tinker | Project action and `val tinker` launch `artisan tinker` with Core-resolved project PHP | Step 5; disposable journey at `artifacts/verification/20261031Tinker/result.txt`, Terminal output not visible to CUA |
| Last site error | Project overview shows the newest exact-host-matched Caddy error from a bounded recent tail | Step 5; PHP-FPM errors remain unscoped and are omitted |
| `.env` read/edit, `.env.example` diff, per-category service wiring | Raw linked-project editor with example diff and explicit revision-checked save; service wiring remains partial | Step 5; disposable UI journey at `artifacts/verification/20261031EnvEditor/result.txt` |
| Meilisearch, MariaDB, MinIO, Typesense, MongoDB | Missing | Step 6 |
| Share via Expose | Missing | Step 6 |
| Xdebug and coverage toggles | Missing | Step 6 |
| Workspaces (git worktree copy with own domain and DB) | Missing | Step 6, on request |
| Change TLD, loopback IP, restart/status/which/open/edit CLI | Partial | Opportunistic |
| Dumps, query insights, N+1 analysis (Pro) | Missing | Out of scope |
| Studio, Forge, Cloud, MCP, AI | Missing | Out of scope |

Rules: a service enum case is not support. Valkey is not Redis. A service log is not an application log. Do not label a feature done until its UI journey works.
