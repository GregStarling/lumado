# Lumado — System Specification (`v0.1`)

**Document type:** Implementation specification for a from-scratch, open-source build of Lumado — a local-first screen capture, annotation, recording, and optional self-hosted sharing product.
**Target release:** `v0.1`  
**Status:** Original design baseline. The local beta implements this plan with the amendments below. See [verification](docs/verification.md) for open acceptance checks.

### Implementation amendments

- The Mac target uses SwiftPM and AppKit with SwiftUI windows. The source lives in `Sources/Lumado`. A small Carbon wrapper isolates system shortcut registration. Editable artwork uses normalized, bottom-left coordinates. The library keeps editable versions and on-device OCR results. The independent sharing queue uses its own WAL database so retries can continue after local edits.
- A region belongs to one display. Full-display capture follows the pointer. Recapture creates a new version. Uploading it requires an explicit share action. A temporary export carries only the flattened image. Opaque redaction is a separate tool from blur and pixelation.
- Segmented SCRecordingOutput files support pause and recovery. A camera panel is composed by the window server. Trimming re-encodes to a separate local version. See [recording notes](docs/recording.md).
- The Node, Express, PostgreSQL and TypeScript viewer live together under `server`. See [server API notes](server/README.md#data-and-api-notes) for additive fields, revision polling and isolation. Failed replacements keep the preceding version live. The server row for each comment identifies the media version. Client and browser default to private links.
- The local beta does not contact an update feed. Signed distribution requires release configuration. RC5 includes manual scrolling screenshots. Decorative background templates and live streaming during recording remain deferred.

**Markers:**
- **[SETTLED]** — Explicitly decided by the project owner.
- **[PROPOSAL]** — Recommended default; confirm or adjust during implementation.
- **[OPEN]** — Minor implementation choice left open for the engineering team.

---

## 1. Product Overview & Principles

Lumado is an **open-source, local-first screen capture, annotation, and recording tool** designed to cost the project maintainer **\$0 in ongoing cloud hosting** (only optional website/GitHub hosting and \$99/year Apple Developer Program for signed/notarized macOS downloads; building from GitHub source is \$0).

### 1.1 Three Operating Modes
1. **Mode 1 — Local-Only (Default, 100% Offline):**
   - `Capture → Annotate → Save to disk / Copy to clipboard`
   - Requires no account, no server, and no internet connection.
2. **Mode 2 — BYO Object Storage (Serverless Sharing):**
   - `Capture → Annotate → Direct S3/R2/MinIO Upload → Copy Public URL`
   - User configures their own S3-compatible bucket and optional public CDN URL. No Lumado server required.
3. **Mode 3 — Self-Hosted Lumado Server (Full Sharing):**
   - `Capture → Annotate → Upload to User's Docker Lumado Server → Copy Short Link → View / Comment / Track`
   - Adds short links, web viewer, password/expiration controls, threaded comments, and basic bot-filtered view analytics.

### 1.2 License & Distribution **[SETTLED]**
- **Desktop Client:** **GPLv3** (permits bundling a static GPL `ffmpeg` binary with `libx264`).
- **Self-Hosted Server & Web UI:** **AGPLv3**.
- **Desktop Distribution:** Direct download (`.dmg` / `.zip` via GitHub Releases, Apple Developer ID signed & notarized, Sparkle auto-updates — no Mac App Store sandbox) plus full build-from-source instructions in the public GitHub repository.
- **Zero SaaS / Zero Billing:** No maintainer-hosted cloud, no Stripe, no StoreKit IAP, no plan tiers, and no SaaS quotas.

---

## 2. Scope (`v0.1` vs. Deferred)

### 2.1 Included in `v0.1`
- **macOS Desktop Client (`macOS 15 Sequoia+`, native Swift / AppKit + SwiftUI):**
  - Screenshots: region (crosshair + magnifier + pixel readout), full screen (multi-display), window picker.
  - Screen recording: region or full screen, system audio + microphone (`ScreenCaptureKit` + `SCRecordingOutput`), optional webcam PiP (`AVCaptureSession`), countdown, pause/resume.
  - GIF recording: screen capture converted locally via bundled static GPL `ffmpeg` with two-pass palette generation.
  - File / clipboard drop: drag-and-drop onto menu-bar icon or paste-from-clipboard.
  - Annotation editor: select/move/resize, arrow, line, rectangle, ellipse, freehand pen, highlighter, text, **destructive blur/pixelate**, crop, step numbering (`1, 2, 3`), color/stroke pickers, undo/redo.
  - Local SQLite (WAL) capture history, thumbnails, search, re-open in editor, and durable offline upload/retry queue.
  - Menu-bar app, customizable global hotkeys, launch-at-login (`SMAppService`), macOS permission onboarding (Screen Recording, Mic, Camera), Sparkle auto-updates, and Keychain credential storage.
  - Export targets: Local-Only (Mode 1), BYO S3/R2 (Mode 2), and Self-Hosted Lumado Server (Mode 3).
- **Self-Hosted Lumado Server (`TypeScript`, Docker):**
  - Modular monolith HTTP API (`/api/v1`) + async background worker tier + Web UI in one TypeScript codebase.
  - PostgreSQL for relational state + durable job queue (`SELECT ... FOR UPDATE SKIP LOCKED`) — zero Redis/Kafka/Elasticsearch required.
  - Pluggable storage driver: **Local Filesystem** (single-container solo self-hosting) OR **S3-Compatible Object Storage** (MinIO, AWS S3, Cloudflare R2, Backblaze B2).
  - First-run admin setup + invite-only registration (`ALLOW_SIGNUP=false` by default) + Personal Access Tokens (`Authorization: Bearer glt_...`).
  - Single-shot (`< 5 MiB`) and resumable multipart (`>= 5 MiB`) uploads with `Idempotency-Key` deduplication and SHA-256 verification (`MAX_UPLOAD_BYTES=500 MiB` default).
  - Media worker: magic-byte MIME sniffing, EXIF orientation normalization + GPS stripping, image thumbnails, video poster frame + web-safe H.264/AAC MP4 fast-start (`-movflags +faststart`), GIF static thumbnail.
  - Short-link resolver (`10`-char base62) + responsive web viewer (image zoom, HTML5 video player, download toggle, password gate, expiration, Open Graph tags on public items only).
  - Threaded comments with optional video `timestamp_ms` anchor (login required by default; `ALLOW_ANONYMOUS_COMMENTS=false`).
  - Basic view analytics (total views, unique views, watch duration & completion %, strict bot/unfurl filtering, salted `ip_hash`).

### 2.2 Deferred to `v1.1+`
- Live `fMP4` (CMAF) chunked streaming upload during recording (instant share link on Stop; note: private HLS requires CDN signed cookies or dynamic manifest rewriting, and trim/abort must purge raw segments).
- Windows desktop client (DXGI + WASAPI + DPAPI) and Linux client.
- Video trim/crop editor (must destructively re-encode/re-segment when added so trimmed frames cannot leak).
- Scrolling screenshot capture.
- WebSocket / SSE realtime push (use polling / refetch-on-focus in `v0.1`).
- Teams, RBAC, folders/collections, SSO (SAML/OIDC).
- Browser extension, CLI, outbound webhooks (require SSRF egress filtering when added), and third-party app integrations (Slack/Jira/etc.).
- Optional self-hosted AI transcription / summaries (local Whisper / LLM).

### 2.3 Permanently Out of Scope
- Maintainer-hosted SaaS, billing/Stripe/StoreKit, Mac App Store sandbox builds, bookmarks, standalone markdown notes, proactive meeting-detection prompts, and mobile apps.

---

## 3. System Architecture

```
┌─────────────────────────────────────────────────────────────────────────┐
│                macOS 15+ DESKTOP CLIENT (Swift, GPLv3)                  │
│  ScreenCaptureKit (SCRecordingOutput) │ Annotation Canvas │ Bundled     │
│  GPL FFmpeg │ SQLite (WAL) History & Job Queue │ macOS Keychain         │
└───────┬──────────────────────────┬──────────────────────────┬───────────┘
        │ Mode 1: Local            │ Mode 2: BYO S3/R2        │ Mode 3: Self-Hosted
        ▼                          ▼                          ▼
  Local Folder +            Direct S3 SigV4 Put /      HTTPS REST (/api/v1)
  macOS Clipboard           Multipart Upload                  │
                                                              ▼
┌─────────────────────────────────────────────────────────────────────────┐
│          SELF-HOSTED LUMADO SERVER (TypeScript, AGPLv3, Docker)          │
│                                                                         │
│  ┌───────────────────────────────────────────────────────────────────┐  │
│  │               MODULAR MONOLITH (REST API + Web UI)                │  │
│  │  Auth/Invites │ Uploads │ Items │ Share/Viewer │ Comments │ Stats │  │
│  └──────────────────────────┬──────────────────────────────┬─────────┘  │
│                             │                              │            │
│                             ▼                              ▼            │
│                      ┌─────────────┐               ┌──────────────┐     │
│                      │ PostgreSQL  │◄──────────────│ Async Worker │     │
│                      │ (Data + Job │ (SKIP LOCKED) │ (FFmpeg /    │     │
│                      │  Queue)     │               │  Sharp/Img)  │     │
│                      └─────────────┘               └──────┬───────┘     │
│                                                           │             │
│  ┌────────────────────────────────────────────────────────┴──────────┐  │
│  │      Pluggable Storage: Local Disk Volume OR S3 / R2 / MinIO      │  │
│  │           Served via Isolated CONTENT_ORIGIN (anti-XSS)           │  │
│  └───────────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────┘
```

### Runtime & Deployment **[SETTLED / PROPOSAL]**
- **Stack:** TypeScript across API server, background worker, and web frontend. **[OPEN]** Specific runtime (Node.js 22 LTS vs. Bun) and HTTP/UI frameworks (e.g., Fastify/Hono + React/Vite + Drizzle/Prisma).
- **Solo Docker Compose:** `lumado-app` (API + Web + optional in-process worker) + `postgres` + local disk volume (`STORAGE_DRIVER=local`).
- **Scalable Docker Compose:** `lumado-web`, `lumado-worker` (horizontally scalable), `postgres`, and external S3/R2 or `minio` (`STORAGE_DRIVER=s3`).

---

## 4. macOS Desktop Client Specification (`v0.1`)

### 4.1 Platform & Frameworks **[SETTLED]**
- **Minimum OS:** `macOS 15.0 (Sequoia)` or later (avoids legacy capture shims and unlocks `SCRecordingOutput`).
- **Native Swift:** AppKit (menu-bar `NSStatusItem`, transparent multi-display capture overlays, global hotkey registration, high-FPS annotation canvas) + SwiftUI (Preferences, Onboarding, Local History).
- **Networking & Storage:** Native `URLSession`, `Security.framework` (Keychain), `SQLite` (WAL mode), `SMAppService` (launch-at-login), `Sparkle` (direct-download updates).

### 4.2 Capture & Recording Pipelines
- **Screenshots:**
  1. Global hotkey / menu-bar click → transparent always-on-top overlay across all displays.
  2. Frame grab via `ScreenCaptureKit` (`SCScreenshotManager`); crosshair + magnifier + pixel coordinates; `ESC` cancels.
  3. Optional Annotation Editor → export PNG (default) or JPEG (configurable quality).
  4. Normalize EXIF orientation prior to editing; strip EXIF GPS tags on export.
- **Screen Recording:**
  1. Region or display selection + audio controls (mic, system audio via `ScreenCaptureKit`, both, or mute) + optional circular/rounded webcam PiP (`AVCaptureSession`).
  2. Optional 3-second countdown; pause/resume; graceful handling of display unplug or audio device switch.
  3. Record hardware-encoded H.264 + AAC directly to a local temp MP4 via `ScreenCaptureKit` (`SCRecordingOutput`, backed by VideoToolbox). When webcam PiP is active, composite frames via CoreImage/Metal into the recording pipeline.
  4. Finalize with `-movflags +faststart` (via bundled `ffmpeg` if remux needed).
  5. **Crash recovery:** Temp files live in `~/Library/Application Support/Lumado/recordings/in-progress/` until committed; unfinished recordings are offered for recovery or discard on relaunch.
- **GIF Recording:**
  1. Capture region/display to temp clip.
  2. Convert locally with bundled static GPL `ffmpeg` using two-pass palette generation:
     `fps=15,scale=<maxWidth>:-2:flags=lanczos,split[s0][s1];[s0]palettegen=reserve_transparent=1[p];[s1][p]paletteuse=dither=bayer`
  3. **[PROPOSAL]** Default duration cap: `60s`; user-configurable FPS (`10`/`15`/`20`) and max width (`800`/`1280`/`original`).
- **Bundled GPL FFmpeg:**
  - Apple silicon (`arm64`) static binary built with `--enable-gpl --enable-libx264`, placed at `Lumado.app/Contents/Helpers/ffmpeg`.
  - Repository includes exact reproducible FFmpeg build script, configure flags, and `COPYING.GPLv3`.
  - Track spawned subprocess PIDs directly and terminate cleanly on cancel/quit (never `killall`).

### 4.3 Annotation Editor
- Tools: Select/move/resize, Arrow, Line, Rectangle, Ellipse, Freehand Pen, Highlighter, Text (full Unicode/Emoji/CJK font fallback), **Blur / Pixelate**, Crop, Step Numbering (`1, 2, 3`), color/stroke pickers, Undo/Redo stack.
- **Destructive Blur Requirement:** Blur/pixelate must irreversibly overwrite the underlying bitmap pixels during export—never stored only as a non-destructive CSS/vector mask in the exported image.
- Internal shape model uses normalized image coordinates (`0.0–1.0`) so high-DPI / large (`> 4K`) images preview smoothly and render crisply at full resolution on export while preserving PNG alpha.

### 4.4 Local History & Durable Offline Queue
- Stored in `~/Library/Application Support/Lumado/lumado.sqlite` (WAL mode):
  - `captures`: `capture_id` (UUID), `local_path`, `thumb_path`, `title`, `type`, `size_bytes`, `created_at`, `target_mode` (`local|s3|server`), `remote_item_id`, `share_url`, `upload_status`.
  - `jobs`: `job_id`, `capture_id`, `kind` (`convert_gif|upload_s3|upload_server`), `state`, `attempts`, `next_run_at`, `payload_json`, `last_error`.
- Failed or offline uploads persist across app restarts, retry with exponential backoff, and appear in a first-class **Failed / Pending Uploads** view with manual Retry and Cancel buttons.

### 4.5 OS Permission Onboarding
- First-launch checklist and Preferences panel showing live status + direct deep links to System Settings for **Screen Recording**, **Microphone**, and **Camera**. If Screen Recording permission is revoked mid-session, display an actionable recovery dialog instead of failing silently.

---

## 5. Mode 2 — BYO Object Storage (Serverless Sharing)

- **Configuration:** Endpoint URL, Region, Bucket Name, Access Key ID, Secret Access Key (macOS Keychain), Key Prefix (default `lumado/{yyyy}/{mm}/`), Public Base URL (e.g., `https://cdn.example.com`), optional `public-read` ACL toggle.
- **Upload Flow:**
  1. Generate a 10-character base62 key (`<prefix><code10>.<ext>`).
  2. Upload directly via S3 SigV4 `PutObject` (`< 5 MiB`) or S3 Multipart Upload (`>= 5 MiB`, `5 MiB` parts).
  3. Copy `<PublicBaseURL>/<key>` to macOS clipboard, show notification, and record URL in local SQLite history.
- **UI clarity:** Explicitly inform the user that BYO mode provides direct file links only (no viewer page, password protection, expiration, comments, or analytics).

---

## 6. Mode 3 — Self-Hosted Lumado Server Specification

### 6.1 Configuration Environment Variables
- **Required on boot (refuse to start if missing):**
  - `DATABASE_URL` — PostgreSQL connection string.
  - `APP_SECRET` — ≥32-byte random secret for cookie/token signing and IP-hash salting.
  - `APP_ORIGIN` — Public web/API origin (e.g., `https://lumado.example.com`).
  - `CONTENT_ORIGIN` — Isolated origin for serving raw user uploads/media (e.g., `https://files.example.com`).
- **Storage & Limits:**
  - `STORAGE_DRIVER` — `local` or `s3` (default `local`).
  - `LOCAL_STORAGE_PATH` (when `local`, e.g., `/data/media`).
  - `S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY` (when `s3`).
  - `MAX_UPLOAD_BYTES` — default `524288000` (`500 MiB`) **[SETTLED]**.
  - `ALLOW_SIGNUP` — default `false` **[SETTLED]**.
  - `ALLOW_ANONYMOUS_COMMENTS` — default `false` **[SETTLED]**.

### 6.2 Auth, First-Run Setup & Invites **[SETTLED]**
1. **First-Run Setup:** When `users` table is empty, the web app redirects to `/setup` (API: `POST /api/v1/auth/setup`) to create the initial Admin user. Once one user exists, `/setup` permanently returns `403 Forbidden`.
2. **Invite-Only Multi-User:** Admins can generate single-use, expiring invite links (`POST /api/v1/auth/invites`, default 7-day expiry). Invitees register via `POST /api/v1/auth/register` with `invite_token`.
3. **Public Signup Toggle:** Disabled by default (`ALLOW_SIGNUP=false`). When set to `true`, `POST /api/v1/auth/register` accepts signups without an invite token.
4. **Sessions & Tokens:**
   - Web UI: `HttpOnly`, `Secure`, `SameSite=Lax` session cookie + `X-CSRF-Token` header on state-changing routes.
   - Desktop / API: Personal Access Tokens (`glt_<random>`), hashed with SHA-256 in DB, revocable anytime in Settings.

### 6.3 Upload Protocol (Unified for Local & S3 Storage)
- **Single-shot (`< 5 MiB`):** `POST /api/v1/items` (`multipart/form-data`) with `Idempotency-Key` and `sha256`.
- **Resumable Multipart (`>= 5 MiB`):**
  1. `POST /api/v1/uploads` with `Idempotency-Key` → returns `upload_id`, `part_size` (`5 MiB`; auto-scaled to `ceil(size / 1000)` if `> 5000 MiB`), and part upload URLs (batched in sets of 10):
     - When `STORAGE_DRIVER=s3`: presigned S3 `UploadPart` URLs.
     - When `STORAGE_DRIVER=local`: authenticated server URLs `PUT /api/v1/uploads/{id}/parts/{part_number}`.
     - *Desktop client executes the exact same `PUT` loop regardless of server storage driver.*
  2. `GET /api/v1/uploads/{id}` returns completed part numbers + fresh URLs for remaining parts (network drop recovery).
  3. `POST /api/v1/uploads/{id}/complete` with `Idempotency-Key` and final `sha256` → server assembles/finalizes object, verifies checksum (`422` on mismatch), creates `Item` + `MediaVersion`, and enqueues a `process_media` job.
- **Abandoned upload cleanup:** Periodic `cleanup_uploads` job aborts and purges incomplete uploads older than 48 hours.

### 6.4 Media Processing Worker
Polls `jobs` via `SELECT ... FOR UPDATE SKIP LOCKED` with exponential backoff (`max_attempts = 5`):
1. **Validation:** Magic-byte MIME sniffing (reject mismatched/disallowed payloads with `failed` state); enforce max image pixel count (`[PROPOSAL]` 100 MP) before decode to block decompression bombs.
2. **Image:** Normalize EXIF orientation, strip GPS EXIF, generate 400px wide `thumb.webp`, record `width` and `height`.
3. **Video:** Probe via `ffprobe`, extract poster frame at ~1s (`poster.jpg`), remux/transcode via `ffmpeg` to web-compatible H.264/AAC MP4 (`-movflags +faststart`) when source codec/container isn't web-safe, record `duration_ms` and dimensions.
4. **GIF:** Validate, generate static `thumb.webp`, record `duration_ms` and dimensions.
5. **Generic File:** Store without inline rendering; assign file-type icon in UI.
6. Transition `items.status`: `uploading → processing → ready` (or `failed` with sanitized `error_message`).

### 6.5 Storage Layout & XSS-Safe Delivery
```
<storage-root>/
  {owner_id}/{yyyy}/{mm}/{item_id}/
    v{version_no}/original.{ext}
    v{version_no}/thumb.webp
    v{version_no}/poster.jpg
    v{version_no}/playback.mp4
```
- **Isolated `CONTENT_ORIGIN`:** Raw media and downloads MUST be served from `CONTENT_ORIGIN` (never `APP_ORIGIN`) with `X-Content-Type-Options: nosniff`. Non-media uploads — explicitly including `.svg`, `.html`, `.htm`, `.xml`, and `.js` — MUST be served with `Content-Disposition: attachment` and `Content-Security-Policy: default-src 'none'; sandbox`.
- **Signed Media Access:** Private and password-protected items use short-TTL HMAC-signed URLs (10 min default) verified by `CONTENT_ORIGIN` or presigned S3 `GetObject` URLs.

### 6.6 Sharing, Access Control & Viewer
URL: `https://<APP_ORIGIN>/<short_code>` (`10`-char base62, ~59.5 bits of entropy; reserved/tombstoned forever on soft delete).

| Visibility | Unauthenticated | Authenticated (Owner) | Authenticated (Other User) |
|---|---|---|---|
| `public` | View | View | View |
| `password` | View after valid password cookie | View | View after valid password cookie |
| `private` | `401` / login prompt | View | `403 Forbidden` |
| *Expired (`expires_at < now`)* | `410 Gone` | View with "Expired" banner | `410 Gone` |
| *Soft-deleted* | `404 Not Found` | `404` / Trash | `404 Not Found` |

- **Password gate:** Argon2id hash, per-IP and per-`short_code` rate limiting, scoped `HttpOnly` signed access cookie.
- **Open Graph metadata:** Rendered **only** for `public`, non-expired, `ready` items — never leak titles or thumbnails for `password` or `private` links.
- **Link permanence:** Uploading a new version (`POST /api/v1/items/{id}/versions`) increments `current_version` while keeping `short_code` unchanged.

### 6.7 Comments & Basic View Analytics
- **Comments:** Threaded (`parent_id`), plain text or strictly sanitized markdown, optional `timestamp_ms` anchor (clicking seeks the video player), and `resolved` boolean toggle. Requires login unless `ALLOW_ANONYMOUS_COMMENTS=true`.
- **Analytics:**
  - Viewer sends `view.started` on load, `heartbeat` every 15s during video playback (`watch_ms`, `completion_pct`), and final flush via `navigator.sendBeacon` on `visibilitychange` + `pagehide` (not deprecated `unload`).
  - **Bot/unfurl filtering:** Ignore known crawler/unfurl UAs (`Slackbot`, `Twitterbot`, `Discordbot`, `facebookexternalhit`, `LinkedInBot`, headless bots) and `?preview=1` requests.
  - **Privacy:** Hash client IP with rotating `APP_SECRET`-derived salt (`ip_hash`); never store raw IPs. Dedupe `unique_views` by `(item_id, session_id)` within a 30-minute window.

---

## 7. Core PostgreSQL Schema (`v0.1`)

```sql
CREATE TABLE users (
  id              UUID PRIMARY KEY,
  email           TEXT NOT NULL UNIQUE,
  display_name    TEXT NOT NULL,
  password_hash   TEXT NOT NULL, -- argon2id
  is_admin        BOOLEAN NOT NULL DEFAULT FALSE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE invites (
  id              UUID PRIMARY KEY,
  created_by      UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token_hash      TEXT NOT NULL UNIQUE, -- sha256(raw_invite_token)
  email_hint      TEXT,
  used_by         UUID REFERENCES users(id) ON DELETE SET NULL,
  used_at         TIMESTAMPTZ,
  expires_at      TIMESTAMPTZ NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE api_tokens (
  id              UUID PRIMARY KEY,
  user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  token_prefix    TEXT NOT NULL,
  token_hash      TEXT NOT NULL UNIQUE, -- sha256(raw_token)
  last_used_at    TIMESTAMPTZ,
  revoked_at      TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE items (
  id                UUID PRIMARY KEY,
  owner_id          UUID NOT NULL REFERENCES users(id),
  short_code        TEXT NOT NULL UNIQUE, -- 10-char base62, never reused
  type              TEXT NOT NULL CHECK (type IN ('image','video','gif','file')),
  title             TEXT NOT NULL DEFAULT '',
  description       TEXT NOT NULL DEFAULT '',
  status            TEXT NOT NULL CHECK (status IN ('uploading','processing','ready','failed')),
  visibility        TEXT NOT NULL DEFAULT 'public' CHECK (visibility IN ('public','password','private')),
  password_hash     TEXT,
  expires_at        TIMESTAMPTZ,
  download_enabled  BOOLEAN NOT NULL DEFAULT TRUE,
  current_version   INTEGER NOT NULL DEFAULT 1,
  version_lock      INTEGER NOT NULL DEFAULT 1, -- optimistic concurrency
  total_views       BIGINT NOT NULL DEFAULT 0,
  unique_views      BIGINT NOT NULL DEFAULT 0,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at        TIMESTAMPTZ
);
CREATE INDEX idx_items_owner_created ON items(owner_id, created_at DESC) WHERE deleted_at IS NULL;

CREATE TABLE media_versions (
  id                UUID PRIMARY KEY,
  item_id           UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  version_no        INTEGER NOT NULL,
  storage_key       TEXT NOT NULL,
  thumb_key         TEXT,
  poster_key        TEXT,
  playback_key      TEXT,
  mime_type         TEXT NOT NULL,
  size_bytes        BIGINT NOT NULL,
  sha256            TEXT NOT NULL,
  width             INTEGER,
  height            INTEGER,
  duration_ms       INTEGER,
  processing_state  TEXT NOT NULL CHECK (processing_state IN ('pending','processing','ready','failed')),
  error_message     TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (item_id, version_no)
);

CREATE TABLE uploads (
  id                UUID PRIMARY KEY,
  owner_id          UUID NOT NULL REFERENCES users(id),
  idempotency_key   TEXT NOT NULL,
  item_id           UUID REFERENCES items(id),
  storage_driver    TEXT NOT NULL CHECK (storage_driver IN ('local','s3')),
  s3_upload_id      TEXT, -- nullable when storage_driver = 'local'
  storage_key       TEXT NOT NULL,
  filename          TEXT NOT NULL,
  declared_mime     TEXT NOT NULL,
  size_bytes        BIGINT NOT NULL,
  part_size         INTEGER NOT NULL,
  status            TEXT NOT NULL CHECK (status IN ('initiated','completed','aborted','expired')),
  expires_at        TIMESTAMPTZ NOT NULL,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (owner_id, idempotency_key)
);

CREATE TABLE upload_parts (
  upload_id       UUID NOT NULL REFERENCES uploads(id) ON DELETE CASCADE,
  part_number     INTEGER NOT NULL,
  etag            TEXT NOT NULL,
  size_bytes      INTEGER NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (upload_id, part_number)
);

CREATE TABLE comments (
  id              UUID PRIMARY KEY,
  item_id         UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  author_id       UUID REFERENCES users(id) ON DELETE SET NULL,
  author_name     TEXT NOT NULL,
  parent_id       UUID REFERENCES comments(id) ON DELETE CASCADE,
  body            TEXT NOT NULL,
  timestamp_ms    INTEGER,
  resolved        BOOLEAN NOT NULL DEFAULT FALSE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_comments_item ON comments(item_id, created_at ASC);

CREATE TABLE view_events (
  id              BIGSERIAL PRIMARY KEY,
  item_id         UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  viewer_id       UUID REFERENCES users(id) ON DELETE SET NULL,
  session_id      TEXT NOT NULL,
  ip_hash         TEXT NOT NULL,
  device_type     TEXT NOT NULL DEFAULT 'unknown',
  referrer        TEXT,
  watch_ms        INTEGER NOT NULL DEFAULT 0,
  completion_pct  SMALLINT NOT NULL DEFAULT 0,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_view_events_item_created ON view_events(item_id, created_at DESC);

CREATE TABLE jobs (
  id              BIGSERIAL PRIMARY KEY,
  kind            TEXT NOT NULL CHECK (kind IN ('process_media','cleanup_uploads')),
  payload         JSONB NOT NULL,
  state           TEXT NOT NULL CHECK (state IN ('queued','running','done','failed')),
  attempts        INTEGER NOT NULL DEFAULT 0,
  max_attempts    INTEGER NOT NULL DEFAULT 5,
  run_after       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_error      TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX idx_jobs_poll ON jobs(run_after) WHERE state = 'queued';
```

---

## 8. Concrete REST API Contracts (`/api/v1`)

**Error envelope (all non-2xx responses):**
```json
{
  "error": {
    "code": "CHECKSUM_MISMATCH",
    "message": "Uploaded file SHA-256 did not match declared checksum.",
    "details": {}
  }
}
```

### 8.1 Auth, Setup & Invites
- `GET /api/v1/auth/status` → `{ "setup_required": true, "signup_allowed": false }`
- `POST /api/v1/auth/setup` `{ "email", "display_name", "password" }` → `201 Created` (only valid when 0 users exist)
- `POST /api/v1/auth/login` `{ "email", "password" }` → sets session cookie + returns `{ "user": { "id", "email", "display_name", "is_admin" } }`
- `POST /api/v1/auth/logout` → clears session cookie (`204`)
- `POST /api/v1/auth/invites` *(admin only)* `{ "email_hint": "teammate@example.com", "expires_in_hours": 168 }` → `201`:
  ```json
  { "invite_id": "01J...", "invite_url": "https://lumado.example.com/register?invite=inv_...", "expires_at": "2026-12-24T19:00:00Z" }
  ```
- `POST /api/v1/auth/register` `{ "email", "display_name", "password", "invite_token": "inv_..." }` → `201 Created` (`invite_token` required whenever `ALLOW_SIGNUP=false`)
- `POST /api/v1/auth/tokens` `{ "name": "Greg MacBook Pro" }` → `201` `{ "id", "token": "glt_...", "prefix": "glt_9a2f" }` *(raw token shown once)*
- `GET /api/v1/auth/tokens` / `DELETE /api/v1/auth/tokens/{id}`

### 8.2 Resumable Multipart & Single-Shot Uploads
- `POST /api/v1/uploads` (`Idempotency-Key` required):
  ```json
  // Request
  { "filename": "demo.mp4", "mime_type": "video/mp4", "size_bytes": 18452010, "title": "Onboarding bug", "visibility": "public" }
  ```
  ```json
  // Response (201 Created)
  {
    "upload_id": "01J...",
    "part_size": 5242880,
    "total_parts": 4,
    "parts": [
      { "part_number": 1, "url": "https://.../part1?sig=...", "expires_at": "2026-12-17T21:00:00Z" },
      { "part_number": 2, "url": "https://.../part2?sig=...", "expires_at": "2026-12-17T21:00:00Z" }
    ]
  }
  ```
- `PUT /api/v1/uploads/{id}/parts/{part_number}` *(used when `STORAGE_DRIVER=local`)* → returns `ETag` header (`200 OK`).
- `GET /api/v1/uploads/{id}` → `{ "upload_id", "completed_parts": [1, 2], "next_parts": [...] }`
- `POST /api/v1/uploads/{id}/complete` (`Idempotency-Key` required):
  ```json
  // Request
  { "sha256": "<64-hex>", "parts": [{ "part_number": 1, "etag": "\"abc\"" }, { "part_number": 2, "etag": "\"def\"" }] }
  ```
  ```json
  // Response (201 Created, or 200 OK on idempotent retry)
  {
    "item": {
      "id": "01J...",
      "short_code": "aB3x9Kq2Lm",
      "share_url": "https://lumado.example.com/aB3x9Kq2Lm",
      "type": "video",
      "title": "Onboarding bug",
      "status": "processing",
      "visibility": "public",
      "created_at": "2026-12-17T20:00:00Z"
    }
  }
  ```
- `POST /api/v1/items` (`multipart/form-data`: `file`, `title`, `visibility`, `sha256`, `Idempotency-Key`) for `< 5 MiB` uploads → returns same `{ "item": ... }` payload.

### 8.3 Items & Versions
- `GET /api/v1/items?type=image&q=bug&cursor=...&limit=30` → `{ "items": [...], "next_cursor": "..." }`
- `GET /api/v1/items/{id}` → full item metadata + current `media_version` + signed URLs.
- `PATCH /api/v1/items/{id}` (requires `If-Match: <version_lock>`; returns `409 Conflict` if stale):
  ```json
  { "title": "Updated", "visibility": "password", "password": "...", "expires_at": "2027-01-01T00:00:00Z", "download_enabled": false }
  ```
- `DELETE /api/v1/items/{id}` → `204 No Content` (soft delete; reserves `short_code`).
- `POST /api/v1/items/{id}/versions` (`multipart/form-data`: `file`, `sha256`) → creates `version_no + 1`, keeps `short_code` unchanged.

### 8.4 Share Viewer, Analytics & Comments
- `GET /api/v1/share/{short_code}` → viewer bootstrap payload (`short_code`, `type`, `title`, `status`, `download_enabled`, `media_url`, `poster_url`, `width`, `height`, `duration_ms`, `created_at`) or `401 PASSWORD_REQUIRED` / `410 LINK_EXPIRED` / `404 NOT_FOUND`.
- `POST /api/v1/share/{short_code}/unlock` `{ "password": "..." }` → sets scoped `HttpOnly` cookie (`200`) or `403` / `429`.
- `POST /api/v1/share/{short_code}/events` `{ "event_type": "started|heartbeat|ended", "session_id": "...", "watch_ms": 15000, "completion_pct": 62 }` → `204 No Content`.
- `GET /api/v1/items/{id}/analytics` *(owner only)* → `{ "total_views", "unique_views", "avg_completion_pct", "recent_views": [...] }`.
- `GET /api/v1/items/{id}/comments` → `{ "comments": [...] }`.
- `POST /api/v1/items/{id}/comments` `{ "body": "...", "timestamp_ms": 12000, "parent_id": null }` → `201 Created`.
- `PATCH /api/v1/items/{id}/comments/{comment_id}` `{ "resolved": true }` → `200 OK`.

---

## 9. Security & Privacy Requirements

1. **Stored XSS Prevention:** All uploaded binaries served exclusively from `CONTENT_ORIGIN` with `X-Content-Type-Options: nosniff`; non-media files (`.svg`, `.html`, `.xml`, `.js`, etc.) forced to `Content-Disposition: attachment` + `Content-Security-Policy: default-src 'none'; sandbox`.
2. **Destructive Blur:** Exported images contain blurred pixel data only; originals are never embedded.
3. **Zero SSRF Surface in `v0.1`:** Server makes zero outbound HTTP requests to user-provided URLs (no bookmarks or webhooks in `v0.1`).
4. **Enumeration & Brute-Force Defense:** 10-char base62 short codes + per-IP rate limiting on `/share/{short_code}`, `/unlock`, and `/auth/login`.
5. **Private Metadata Protection:** No OG title/thumbnail/image tags rendered for `password` or `private` links.
6. **Hardened Media Processing:** Magic-byte MIME verification, `MAX_UPLOAD_BYTES` enforcement (`500 MiB` default), image decompression pixel ceiling, and bounded worker CPU/memory/timeout limits on `ffmpeg`.
7. **Safe Self-Host Defaults:** Refuse startup without `APP_SECRET`, `APP_ORIGIN`, and `CONTENT_ORIGIN`; `ALLOW_SIGNUP=false` and `ALLOW_ANONYMOUS_COMMENTS=false` by default.

---

## 10. Observable Acceptance Criteria (`v0.1`)

1. **Offline Local-First Desktop:** On macOS 15+ with networking disabled and no server configured, a user can capture a region/window/full screenshot, annotate (arrow, text, destructive blur, crop), save locally, copy PNG to clipboard, and browse local history.
2. **Destructive Blur Proof:** Inspecting the exported PNG bytes after blurring sensitive text confirms original pixel values are permanently replaced.
3. **Screen & GIF Recording:** Recording a 15s clip with system audio + mic (and optional webcam PiP + pause/resume) via `SCRecordingOutput` produces an in-sync H.264/AAC MP4; recording a 5s GIF via bundled static GPL `ffmpeg` produces a valid animated GIF with zero orphaned `ffmpeg` processes on finish or cancel.
4. **Permissions & Offline Durability:** Revoking Screen Recording permission shows an actionable macOS System Settings prompt; launch-at-login persists across reboot; an upload initiated offline survives app quit/relaunch via SQLite WAL and completes once online without duplicating the server item.
5. **BYO S3/R2 Mode:** Configuring an S3/R2/MinIO bucket uploads a screenshot directly via SigV4 and copies the working public URL to clipboard with zero Lumado server running.
6. **Self-Hosted Setup & Invite Flow:** `docker compose up` starts cleanly with `STORAGE_DRIVER=local` or `s3`; visiting `/` prompts first-run admin setup, locks `/setup` afterward, blocks uninvited public signups by default, and allows registering via an admin-generated single-use invite link.
7. **Resumable Upload & Integrity:** Uploading a `> 15 MiB` video survives an interrupted transfer, resumes missing parts via `GET /api/v1/uploads/{id}`, rejects a bad SHA-256 with `422`, and finishes processing with a valid poster and playable MP4.
8. **Security Isolation:** Uploading an `.svg` or `.html` with `<script>alert(1)</script>` cannot execute script in `APP_ORIGIN`; password links block unauthenticated media and omit OG previews; expired links return `410`; deleted items return `404` and tombstone `short_code`; uploading `v2` preserves `short_code`.
9. **Comments & Bot-Filtered Analytics:** Posting a timestamped comment seeks the video player on click; anonymous comments are rejected by default; requests with `Slackbot-LinkExpanding` UA record `0` views; real browser views increment `total_views`/`unique_views` and flush `watch_ms` on `pagehide`/`visibilitychange`.
10. **Open-Source Build Hygiene:** Cloning the GitHub repo and following `README.md` builds the macOS app (including reproducible GPL `ffmpeg` build script + `COPYING.GPLv3`) and the Docker images (with `COPYING.AGPLv3`).

---

## 11. Remaining Implementation Choices (`[OPEN]`)

These don't block the spec and can be chosen at project-scaffold time:
1. **TypeScript runtime & frameworks:** Node.js 22 LTS vs. Bun; Fastify vs. Hono; Drizzle vs. Prisma; React + Vite vs. Next.js for the Web UI.
2. **macOS global hotkey library:** Lightweight Swift `CGEventTap` / modern hotkey wrapper (no legacy `Carbon` dependency if avoidable, or isolated minimal wrapper if needed for sandbox-free global registration).
3. **Repository layout:** Single monorepo (`apps/macos`, `apps/server`, `apps/web`, `packages/shared`, `scripts/build-ffmpeg.sh`) vs. split desktop/server repos. *(Proposal: single monorepo so anyone can inspect, build, and issue-track Lumado in one place.)*
