# Deploy and Host Dawarich on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/dawarich-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=dawarich)

[Dawarich](https://github.com/Freika/dawarich) is a self-hosted alternative to Google Timeline: it keeps your location history and shows it on a map, with trips, visited places, countries and cities, and yearly and monthly stats. Your phone sends points through OwnTracks, Overland or the Dawarich iOS and Android apps, and you can import years of history from Google Takeout, GPX, GeoJSON, KML and other formats. This template runs the official image, pinned to a release, with PostGIS and Redis, and creates your admin account on the first boot.

## About Hosting Dawarich

- **Yours from the first second.** Upstream lets whoever opens a new server first register as its admin. Here your admin is created from `ADMIN_EMAIL` and the generated `ADMIN_PASSWORD` before the server answers, so that page is never open, and public sign-up is off: you add people yourself.
- **Three services.** Dawarich (the web app with its background jobs in the same process), PostGIS (Postgres with the geospatial extension Dawarich needs) and Redis (the job queue and cache). Each keeps its data on a volume: imported files and exports, the database, and queued jobs all survive redeploys and upgrades.
- **Secrets generated.** The session secret, the three keys that encrypt two-factor secrets (so 2FA works out of the box), the admin password, and the PostGIS and Redis passwords are generated at deploy.
- **A clear page instead of a crash loop.** If a setting is missing, PostGIS or Redis refuses the password or doesn't answer, the database has no PostGIS, or the service has too little memory, the domain shows a page that says what to fix.

## Common Use Cases

- A private replacement for Google Maps Timeline after Google moved it onto phones only
- Recording where you go from your phone with OwnTracks, Overland or the Dawarich app
- Importing years of Google Takeout history and browsing it by day, trip or country
- Travel stats: distance per month, countries and cities visited, places you return to
- Sharing your location with family members on the same instance

## Dependencies for Dawarich Hosting

- PostGIS (included)
- Redis (included)
- A phone app that sends locations over HTTPS: OwnTracks, Overland, or Dawarich for iOS or Android

### Deployment Dependencies

- [Dawarich on GitHub](https://github.com/Freika/dawarich)
- [Dawarich documentation](https://dawarich.app/docs/intro)
- [Template source on GitHub](https://github.com/two-workspaces/dawarich)

### Implementation Details

**Sign in.** Wait for the first deploy (the first boot creates the tables and loads country, region and time-zone shapes, under a minute), open the Dawarich service's domain and sign in with `ADMIN_EMAIL` and `ADMIN_PASSWORD` from its **Variables** tab. They are used only while the database has no account: change your email or password later under **Account** in Dawarich.

**Connect your phone.** Open **Account** in Dawarich: it shows your API key and the full addresses to paste into each app.
- **Dawarich for iOS or Android:** the instance address (`https://your-domain`) and the API key.
- **OwnTracks:** Mode HTTP, URL `https://your-domain/api/v1/owntracks/points?api_key=YOUR_KEY`.
- **Overland:** Receiver Endpoint `https://your-domain/api/v1/overland/batches?api_key=YOUR_KEY`.

Anyone with the key can add points to your account, so keep it private; **Account** can generate a new one.

**Import your history.** **My data → Imports → New import** takes Google Takeout (Records.json, Semantic Location History, the phone's Timeline export), GPX, GeoJSON, KML, OwnTracks `.rec` and more. Files are uploaded to the volume and processed in the background.

**More people.** Sign-up is closed. As admin, add users under **Settings → Users**, or turn registration on there. Family location sharing works between accounts on the instance.

**Memory.** Measured on Railway: at rest Dawarich uses about 0.3 to 0.5 GB, PostGIS under 0.1 GB plus cache and Redis about 30 MB. With 1 GB per service, 3,000 OwnTracks points, 10,000 Overland points and 1,200 page views in parallel were all answered (Dawarich peaked at 0.52 GB), and a 250,000-point Google Records.json imported in under two minutes (peak 0.66 GB). On Railway's Free plan (0.5 GB per service) Dawarich starts, records from phones and serves the map: below 1 GB the template turns Ruby's JIT off and runs one background job at a time to save memory. Imports and long histories need 1 GB for Dawarich and for PostGIS: at 0.5 GB a 60,000-point Google import finished, but the work that follows it (tracks, stats) pushed Dawarich over the limit. It restarts by itself in seconds; a job cut off that way isn't retried, so an import can stay at "processing". Below 450 MB the domain shows what to change instead.

**Reverse geocoding (place names).** Off by default. Set a provider as admin under **Settings → Instance** (Photon, Nominatim, Geoapify or LocationIQ). It queues a geocoding job in Redis for every point without a place name, so a long history can mean millions of queued jobs: give Redis memory to match, or let one import finish before the next.

**Background jobs.** Admins can watch the queues at `/sidekiq`. `BACKGROUND_PROCESSING_CONCURRENCY` sets the job threads (2 by default, 1 under 1 GB).

**Custom domain.** Add it to the Dawarich service, add it to `APPLICATION_HOSTS` (comma-separated) and redeploy. Dawarich answers only on the hosts listed there; the Railway domain is always allowed.

**Locked out.** Ten wrong passwords lock an account for an hour. To unlock it sooner, with the Railway CLI linked to this project: `railway ssh --service Dawarich`, then `cd /var/app && bundle exec rails runner 'User.find_by(email: "you@example.com").unlock_access!'` (on 0.5 GB, this second Rails process can push Dawarich over its limit; it restarts by itself).

**Email.** Dawarich sends invitations and password resets by SMTP (`SMTP_SERVER`, `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_FROM`). Railway opens outbound SMTP on the Pro plan only; without it, add users with a password yourself.

**Upgrades.** The template pins a Dawarich release. Each new release is tested and pushed to the template's repository, and Railway offers it to your deploys as an update; Dawarich runs its migrations on the next boot. Since 1.26 one import file can be at most 2 GB and an account can upload 4 GB a day; set `DIRECT_UPLOAD_MAX_BYTES` on Dawarich to raise the file limit (the daily limit is twice that).

## Why Deploy Dawarich on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying Dawarich on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.

---

Dawarich is a trademark of its owners; this is an independent community template, not an official Dawarich product. Dawarich is licensed under AGPL-3.0; the template's own files are MIT.
