# Sharing a capture

Glint defaults to **Local only**. Open **Sharing destinations…** in the menu bar to enable uploads. Save your choice, then select **Share** on a capture. The first Share in local mode opens the settings without sending anything.

## Object storage

Supply a region-specific HTTPS S3 endpoint, signing region, bucket, prefix, public base URL and keys. Glint uses path-style requests. For R2 use the region your account specifies, generally `auto`. The public base should point to the root of the bucket on a site or CDN that serves the uploaded objects. Leave the public-read ACL switch off unless your provider needs it. Allow unauthenticated HEAD and GET requests at the public URL. Redirects are disabled.

Every upload creates a new object. Anyone with the URL can read it. The bucket owner manages removal, cache expiry and cleanup of abandoned multipart uploads. If Glint cannot confirm public access, the file may already exist. Check the bucket before trying another upload. Retry repeats the access check when the upload has succeeded.

## Glint server

Create a personal access token in the server web app. Enter your HTTPS app URL and token. Local fixtures can use HTTP on loopback. New server links default to **Only me**. Use the web app to set a password, an expiration date, download preferences or remove an item.

Share a revision from the same capture group to choose **Update Link** or **Create New Link**. Updates retain existing permissions. Server processing may continue after the link becomes available.

## Recovery and privacy

**Uploads…** lists progress, failures, retries and completed links. Transient failures retry from five seconds up to an hour between attempts. Local mode pauses the queue. Restore the saved destination and visibility to resume. For expired server sessions, cancel and share again.

The Keychain holds access keys and tokens. Fields left empty reuse credentials for that destination. Glint stores non-secret settings in `sharing.json`, immutable export copies under `Share Outbox`, and job records and links in `share-queue.sqlite` in the Glint application support folder. Cancel removes a pending local snapshot. Canceling a transfer or forgetting a link does not delete published data. Deleting history and canceling a pending share are separate actions.

Automatic copy applies only to the latest foreground request, within 15 seconds, without a retry or a later pasteboard change. Otherwise use **Copy Link** in Uploads.

## Verification

Run `swift test --filter ShareTests` for isolated tests. The opt-in tests below require disposable fixtures on 127.0.0.1. Use synthetic credentials and separate public and server buckets. The server fixture token must belong to your disposable local instance.

```sh
export GLINT_TEST_PUBLIC_S3='http://fixture:fixture-secret@127.0.0.1:9000/public-test'
swift test -Xswiftc -DGLINT_LOOPBACK --filter ShareLoopbackTests.testDirectS3
export GLINT_TEST_SERVER_PORT=49520
export GLINT_TEST_FIXTURE_TOKEN='replace-with-disposable-token'
swift test -Xswiftc -DGLINT_LOOPBACK --filter ShareLoopbackTests.testGlintAPI
```

The live fixture tests transfer 125 B, 5 MiB, 16 MiB plus 7 B, 127 B and 52 MiB. The two largest stop after part one, reopen SQLite and resume. Direct checks compare downloaded bytes. Server checks retain one item and URL through all revisions. Dispose of test storage after the run.

A single development run on loopback with RustFS 1.1.0 measured 0.15 s for a direct 125 B object and 0.80 s for a resumed 52 MiB object, including public HEAD. Through the local Glint server with S3 storage the corresponding links took 0.47 s and 3.78 s. These samples exclude downstream media processing. Actual provider performance, system Keychain prompts, and live clipboard interaction remain unverified.
