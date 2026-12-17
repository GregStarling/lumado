# Glint

Open-source, local-first macOS 15+ screen capture, annotation, and recording tool designed with zero ongoing maintainer hosting costs and three operating modes:

1. **Local-Only (Default, 100% Offline):** Capture, annotate, save locally, and copy to clipboard with no account or server.
2. **BYO Object Storage:** Upload directly from the desktop app to your own S3-compatible bucket (AWS S3, Cloudflare R2, MinIO, Backblaze B2) and copy the public URL.
3. **Self-Hosted Glint Server (Optional):** Run your own Docker-based TypeScript + PostgreSQL server for short links, a web viewer, password/expiration controls, threaded comments, and bot-filtered view analytics.

> **Status:** `v0.1` specification phase — implementation has not started yet.

## Documentation

- [System Specification (v0.1)](./SPEC.md)

## License

- **macOS Desktop Client:** GPLv3
- **Self-Hosted Server & Web UI:** AGPLv3

Full license files (`COPYING.GPLv3`, `COPYING.AGPLv3`) will be added alongside the implementation.
