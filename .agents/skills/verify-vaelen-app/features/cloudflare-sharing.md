# Cloudflare sharing

## User journey

Open the Workspace Projects window and expand the linked project Storefront. Its ready `storefront.test` route offers **Share with Cloudflare…**. Open the share sheet and check the public-link warning, optional allowed email field, and Quick Tunnel notice. Start sharing and confirm the connecting state, public URL, **Copy Share URL**, allowed email summary, and **Stop Sharing** controls. Stop sharing and confirm the public URL and Stop action disappear.

Use the `project-sharing` Settings fixture to inspect the synthetic share sheet and active URL controls. Fixture Start and Stop update only in-memory UI state. Never treat fixture presentation as proof of Core or tunnel behavior.

## Live acceptance

Use a disposable linked project with a healthy Caddy route. Start sharing through the UI and confirm the returned Quick Tunnel URL opens that exact route. The origin must receive its project hostname as the HTTP Host header. Confirm Stop terminates the owned `cloudflared` process and the URL no longer reaches the origin. If the route is being removed, reassociated, or Caddy stopped, stop sharing first.

For the optional email restriction, confirm a permitted address receives Cloudflare's one-time PIN flow and an unlisted address cannot access the site. Do not use private project data for an unauthenticated public test.

## Boundaries

Cloudflare Quick Tunnels are temporary development previews. The URL changes at each start and is publicly reachable by anyone holding it unless email restrictions are configured. Quick Tunnels have no uptime guarantee, a 200 concurrent request limit, and no Server-Sent Events support. A fixture does not prove package download or integrity, route ownership, host-header forwarding, remote DNS, access enforcement, child cleanup, or quit recovery.
