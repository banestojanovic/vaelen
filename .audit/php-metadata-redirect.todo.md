# PHP provider metadata redirect policy

- [x] Reproduce the behavior on the matching surface and confirm the redirect chain.
- [x] Trace catalog-feed and license-notice fetch paths; artifact downloads already have an allowlist.
- [x] Apply exact HTTPS host policies to each metadata fetch and test through URLSession redirects before and after the fix. This landed in `47766b3`; the focused metadata redirect selection passed again on 2026-10-24.
- [x] Run focused tests. All seven `PHPProviderDiscoveryTests/testProviderMetadataRedirect` tests passed on 2026-10-24.
- [x] Run an isolated real PHP 8.4.24 to 8.4.27 update acceptance. One test passed with zero failures and zero skips on 2026-10-24. The four archives and redirect-chain/SHA-256 report are in `/private/tmp/vaelen-php-real-update-20261024`; `acceptance-confirmed.log` records the passing XCTest output. The isolated runtime cleanup assertions passed. No live app update was run.
- [x] Review the existing metadata implementation and regression coverage in `47766b3`; `git show --check` is clean. No new source diff remains to commit. The isolated package acceptance passed; the installed PHP runtime was already healthy at 8.4.27, so no live update was issued.
- [x] Rerun the artifact and metadata redirect filters in the canonical checkout on 2026-10-28; the focused command passed and no new behavior gap was found.

## Observed provider behavior

- The provider feed and license index return HTTP 200 without redirects.
- A component license notice redirects from `dl.static-php.dev` through a relative `/down` path to `static-php-cli.fra1.digitaloceanspaces.com`, which is already in the provider host allowlist.
- The actual 8.4.24 and 8.4.27 CLI/FPM archives are each about 37 MB. No PHP package archives are currently cached in the repository cache or Vaelen download cache.
- The installed app had PHP 8.4.27 healthy and serving six projects on 2026-10-24. No live package update was triggered.
