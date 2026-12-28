# Lumado Server

Use this optional server for private links, passwords, expiry, threaded review, and view statistics. The native app works without it. The server, worker, and web client use the [AGPLv3](../COPYING.AGPLv3).

## Try it locally

Use Node 22.16+ with npm, FFmpeg and ffprobe available on PATH. From this directory run

```sh
npm ci
npm run demo
```

Open the local URL that appears. This demo creates a **temporary** PostgreSQL 17 instance and temporary media directory. Use only test data. Quitting the demo discards them. The PostgreSQL fixture runs as an ordinary user. It does not require a system database. For a predictable port, use `LUMADO_DEMO_PORT=8787 npm run demo`.

## Keep your library

With Docker Engine and Docker Compose v2, start in this directory. Run the first command once. Keep the generated values for subsequent starts, including upgrades.

```sh
(umask 077 && set -C && printf 'POSTGRES_PASSWORD=%s\nAPP_SECRET=%s\n' "$(openssl rand -hex 24)" "$(openssl rand -hex 32)" > .env)
docker compose up --build --wait
```

The first command refuses to overwrite an existing `.env`. The server listens on the Docker host's loopback interface. Open [Lumado](http://127.0.0.1:8787) and create your administrator account **before** allowing other people to reach the server. The first successful setup creates the only initial administrator. A separate media origin at `http://localhost:8787` is intentional. Keep both hostnames available in your browser.

- Open **Settings** and create a token for your Mac. Copy it immediately. Enter the server address and token in Lumado on your Mac. Revoke a token in Settings to stop that device from uploading.
- Create a one-use invitation link in Settings to add a member. The link expires in seven days. Recipients sign in to comment by default. Each member manages their own library.
- Upload a file in the browser or from your Mac. The browser defaults to **Only me**. Check the visibility before sharing. Anyone who has a public link can view the current capture. Passwords must contain at least eight characters.
- Use **Replace** to keep a link while changing its contents. Previous versions and their discussions remain available to the owner. Choose a version in the viewer or compare an image with the previous version. Copying the link always shares the current version.
- **Remove link** takes all versions offline and reserves the address. This is a soft deletion. It keeps the underlying records and files. Existing copies saved by recipients remain outside Lumado's control.
- Use `docker compose logs -f lumado-app` for logs and `docker compose down` to stop. Preserve the named PostgreSQL and media volumes. Back up both volumes and the private environment settings together before an upgrade. Keep private backups of S3 media if using a bucket.

## Deploy on your own host

Set both public origins in `.env`, for example `APP_ORIGIN=https://lumado.example.org` and `CONTENT_ORIGIN=https://files.example.org`. Use two distinct hostnames, no trailing slash, and HTTPS outside loopback. Configure a TLS reverse proxy for both origins to forward to the loopback port 8787, preserving each original Host header. Configure the proxy's upload size and timeout for your usage. To supply individual viewer addresses for rate limits, configure the proxy to overwrite forwarded addresses and set `TRUST_PROXY_HOPS=1` when exactly one trusted proxy sits in front. Default limits apply to the direct connection address. The operator controls reverse proxy logs. Avoid retaining viewer addresses or signed query strings.

The default `STORAGE_DRIVER=local` uses a named volume. To start a new installation with a private S3-compatible bucket, set these additional environment values before first start.

```dotenv
STORAGE_DRIVER=s3
S3_ENDPOINT=https://objects.example.org
S3_REGION=us-east-1
S3_BUCKET=lumado-media
S3_ACCESS_KEY_ID=replace-me
S3_SECRET_ACCESS_KEY=replace-me
```

Use a dedicated bucket and credentials scoped to object reads, writes, deletes, and multipart create, upload, list, complete and abort. The endpoint must accept path-style requests and be reachable by the server and upload clients. Web uploads of 5 MiB or larger use direct signed part URLs. Allow PUT from the exact app origin in bucket CORS, allow request headers, and expose ETag. The service reads back each completed object to verify SHA-256. Media retrieval goes through the isolated content origin. No automatic migration between storage drivers is included. Keep the driver fixed for an existing library.

Defaults are `MAX_UPLOAD_BYTES=524288000`, `ALLOW_SIGNUP=false` and `ALLOW_ANONYMOUS_COMMENTS=false`. Increasing the server size limit does not change the browser's 500 MiB cap. Browser uploads hash a file in memory. The desktop client is preferable for large videos and interrupted transfers.

The app container includes one worker. Run separate worker processes with

```sh
LUMADO_APP_ROLE=web docker compose --profile workers up --build --wait --scale lumado-worker=2
```

Workers share the storage volume and PostgreSQL. Each claims one queued job at a time. Transient processing errors retry up to five times. An interrupted transaction releases the claim. The job table also drives staging cleanup. Incomplete transfers expire after 48 hours.

For a service outside Docker, provide `DATABASE_URL`, `APP_SECRET`, `APP_ORIGIN` and `CONTENT_ORIGIN` as environment variables, install FFmpeg with libx264 and AAC support, and run `npm ci && npm run build && npm start`. Default bind and port are `127.0.0.1:8080`. Use `LOCAL_STORAGE_PATH` for the durable media directory and `LUMADO_TMP` for private staging space. Budget room for the original, processing files, and renditions. Apply CPU and memory limits to the service. Docker Compose caps each app or worker at two CPUs and 2 GiB.

## Verification

Run tests from this directory. They start fresh local instances with synthetic data.

```sh
npm test
npx playwright install chromium
npm run browser
```

For an existing Chromium executable set `LUMADO_CHROMIUM` and skip the installation. Set `LUMADO_RENDER` to a directory for browser screenshots. Screenshots of Settings may contain temporary demo tokens. Do not publish them. The browser pass covers setup, tokens, invitations, upload, comments, version comparison, password sharing, view counts, and video seeking at desktop and phone widths. The automated non-crawler branch uses a synthetic viewer identifier.

The browser command also runs a keyboard walkthrough and axe-core scans. Run `npm run accessibility` for that check alone. It exercises setup, settings, upload, discussion, zoom and password-protected guest access in Chromium with a temporary local database. It checks focus behavior and scans each screen at 320 and 1290 CSS pixels in both light and dark modes. Real device and screen reader usability still need human review.

The browser command also runs a local viewer recovery test. It delays and fails discussion requests, expires image and download URLs during comparison, and simulates a third version becoming current. You can repeat this check after a build with `node test/viewer-recovery.mjs`.

On a Mac with the desktop dependencies installed, run the combined desktop, service and browser suite from this folder with a local [RustFS](https://github.com/rustfs/rustfs/releases/tag/1.1.0) executable (tested with 1.1.0).

```sh
LUMADO_RUSTFS=/absolute/path/to/rustfs npm run integrated
```

The launcher binds temporary services to loopback and creates its own data directory, credentials and buckets. One bucket allows anonymous reads of synthetic direct-share fixtures locally. The others are private. Stop with Ctrl-C or let the suite clean up. The Mac device checks remain opt-in as described in [verification](../docs/verification.md).

To check the license in the final runtime image, build with `docker build -t lumado-qa:local .` here, then set `LUMADO_TEST_IMAGE=lumado-qa:local` when running the combined checks. The image check uses the local image with networking disabled.

By default the API suite runs against disk. To repeat with S3 set `LUMADO_TEST_S3` to an HTTP URL of the form `http://testkey:testsecret@127.0.0.1:9000/throwaway-bucket` for a disposable local path-style service in us-east-1. Create its bucket first. The fixture only accepts loopback, stores test objects under fresh prefixes and leaves bucket disposal to the operator. Never use production data or credentials.

## Data and API notes

The REST contract is in [the system specification](../SPEC.md). Browser sessions use an HTTP-only cookie and the CSRF value from `GET /api/v1/auth/status`. On HTTPS the cookie also has Secure set. Desktop clients send a bearer token. Upload starts, completions and single images use an Idempotency-Key. For a multipart replacement include the existing item_id at initiation. The upload response identifies the submitted revision with `item.version_no`. Poll `GET /api/v1/items/{id}?version={version_no}` until its status is ready or failed. A pending or failed replacement leaves the prior version and its discussion at the public URL. Failed replacements still consume version numbers. A later successful revision becomes current atomically. The status response includes completed_part_etags alongside part numbers. Sessions are revocable by sign-out and expire after 30 days.

Rendered images are auto-oriented and re-encoded without EXIF. Video uses H.264/AAC playback MP4 and a poster frame. Original uploads are retained privately in storage. The viewer and download links use processed renditions for images and videos. Other files are delivered as attachments. Hiding a download option cannot stop someone saving content they can view.

A public view records an approximate session count, watch duration, completion and device class. Lumado hashes the connecting IP address with a daily changing value. Sessions are deduplicated within a rolling 30-minute window. User agent filtering and browser events are best-effort estimates. Browser privacy settings, bots and interrupted connections can affect totals.
