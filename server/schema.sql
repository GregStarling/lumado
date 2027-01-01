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
CREATE INDEX IF NOT EXISTS idx_api_tokens_user ON api_tokens(user_id, created_at DESC);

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
  completion_pct_sum   BIGINT NOT NULL DEFAULT 0,
  completion_pct_count BIGINT NOT NULL DEFAULT 0,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  deleted_at        TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_items_owner_created_id ON items(owner_id, created_at DESC, id DESC) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_items_owner_type_created_id ON items(owner_id, type, created_at DESC, id DESC) WHERE deleted_at IS NULL;

CREATE TABLE media_versions (
  id                UUID PRIMARY KEY,
  item_id           UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  version_no        INTEGER NOT NULL,
  storage_key       TEXT NOT NULL,
  thumb_key         TEXT,
  poster_key        TEXT,
  playback_key      TEXT,
  renditions JSONB NOT NULL DEFAULT '{}',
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
  options JSONB NOT NULL,
  checksum TEXT,
  cleaned_at TIMESTAMPTZ,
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
CREATE INDEX IF NOT EXISTS idx_uploads_uncleaned ON uploads(created_at) WHERE cleaned_at IS NULL;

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
  version_no INTEGER NOT NULL,
  author_id       UUID REFERENCES users(id) ON DELETE SET NULL,
  author_name     TEXT NOT NULL,
  parent_id       UUID REFERENCES comments(id) ON DELETE CASCADE,
  body            TEXT NOT NULL,
  timestamp_ms    INTEGER,
  resolved        BOOLEAN NOT NULL DEFAULT FALSE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_comments_item ON comments(item_id, created_at ASC);
CREATE INDEX IF NOT EXISTS idx_comments_item_version ON comments(item_id, version_no, created_at ASC);

CREATE TABLE view_events (
  id              BIGSERIAL PRIMARY KEY,
  item_id         UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  viewer_id       UUID REFERENCES users(id) ON DELETE SET NULL,
  session_id      TEXT NOT NULL,
  ip_hash         TEXT NOT NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  device_type     TEXT NOT NULL DEFAULT 'unknown',
  referrer        TEXT,
  watch_ms        INTEGER NOT NULL DEFAULT 0,
  completion_pct  SMALLINT NOT NULL DEFAULT 0,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_view_events_item_created ON view_events(item_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_view_events_item_id_desc ON view_events(item_id, id DESC);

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
CREATE TABLE sessions (
  token_hash text PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  expires_at timestamptz NOT NULL DEFAULT now() + interval '30 days'
);
CREATE INDEX IF NOT EXISTS idx_sessions_expires ON sessions(expires_at);
CREATE INDEX IF NOT EXISTS idx_events_session ON view_events(item_id,session_id,updated_at DESC);
DO $$
BEGIN
  CREATE EXTENSION IF NOT EXISTS pg_trgm;
  CREATE INDEX IF NOT EXISTS idx_items_title_trgm ON items USING gin (title gin_trgm_ops) WHERE deleted_at IS NULL;
EXCEPTION WHEN insufficient_privilege OR undefined_file OR feature_not_supported THEN
  RAISE NOTICE 'pg_trgm extension unavailable; skipping trigram index';
END $$;
INSERT INTO jobs (kind,payload,state) VALUES ('cleanup_uploads','{}','queued');
