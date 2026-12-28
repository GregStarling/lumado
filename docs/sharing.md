# Sharing a capture

Lumado defaults to **Local only**. Select **Share** to inspect the outgoing image or file. Choose **Share via Mac** and pick an available service such as AirDrop, Mail or Messages. No Lumado account or storage configuration is required. Copy and Save are available in the same preview. Images leave as a flattened PNG, including both sides in Compare. Movies and files are sent whole, including their metadata.

For a web address, choose **Set up links…** or open **Sharing destinations…** from Quick Capture. Return to **Share** and check the displayed destination and access setting before using **Create link…**. A comparison creates a new item and does not update either version’s link.

## Object storage

Supply a region-specific HTTPS S3 endpoint, signing region, bucket, prefix, public base URL and keys. Lumado uses path-style requests. For R2 use the region your account specifies, generally `auto`. The public base should point to the root of the bucket on a site or CDN that serves the uploaded objects. Leave the public-read ACL switch off unless your provider needs it. Allow unauthenticated HEAD and GET requests at the public URL. Redirects are disabled.

Every upload creates a new object. Anyone with the URL can read it. The bucket owner manages removal, cache expiry and cleanup of abandoned multipart uploads. If Lumado cannot confirm public access, the file may already exist. Check the bucket before trying another upload. Retry repeats the access check when the upload has succeeded.

## Lumado server

An operator must first run a Lumado server. Lumado does not provide a hosted account. Team members can use **Join with an invitation or sign in…**. Enter the one-use invitation from the administrator or your server’s HTTPS address, check the displayed host, enter your account details and select the intended visibility. Lumado creates a revocable device token in the web account, saves it to Keychain and ends the setup session. The password is not saved. If account creation succeeded but connection failed, sign in with the server address. Finish or cancel pending transfers for the same host before switching accounts.

Alternatively, create a personal access token in the server web app. Enter your HTTPS app URL and token. Local fixtures can use HTTP on loopback. New server links default to **Only me**. Use the web app to set a password, an expiration date, download preferences or remove an item.

Share a revision from the same capture group to choose **Update Link** or **Create New Link**. Updates retain existing permissions. Server processing may continue after the link becomes available.

## Recovery and privacy

**Uploads…** lists progress, failures, retries and completed links. Transient failures retry from five seconds up to an hour between attempts. Local mode pauses the queue. Restore the saved destination and visibility to resume. For expired server sessions, cancel and share again.

The Keychain holds access keys and tokens. Fields left empty reuse credentials for that destination. Lumado stores non-secret settings in `sharing.json`, immutable export copies under `Share Outbox`, and job records and links in `share-queue.sqlite` in the Lumado application support folder. Cancel removes a pending local snapshot. Canceling a transfer or forgetting a link does not delete published data. Deleting history and canceling a pending share are separate actions.

Automatic copy applies only to the latest foreground request, within 15 seconds, without a retry or a later pasteboard change. Otherwise use **Copy Link** in Uploads.

## Verification

Run `swift test --filter ShareTests` for isolated tests. The opt-in tests below require disposable fixtures on 127.0.0.1. Use synthetic credentials and separate public and server buckets. The server fixture token must belong to your disposable local instance.

```sh
export LUMADO_TEST_PUBLIC_S3='http://fixture:fixture-secret@127.0.0.1:9000/public-test'
swift test -Xswiftc -DLUMADO_LOOPBACK --filter ShareLoopbackTests.testDirectS3
export LUMADO_TEST_SERVER_PORT=49520
export LUMADO_TEST_FIXTURE_TOKEN='replace-with-disposable-token'
swift test -Xswiftc -DLUMADO_LOOPBACK --filter ShareLoopbackTests.testLumadoAPI
```

The live fixture tests transfer 125 B, 5 MiB, 16 MiB plus 7 B, 127 B and 52 MiB. The two largest stop after part one, reopen SQLite and resume. Direct checks compare downloaded bytes. Server checks retain one item and URL through all revisions. Dispose of test storage after the run.

A single development run on loopback with RustFS 1.1.0 measured 0.15 s for a direct 125 B object and 0.80 s for a resumed 52 MiB object, including public HEAD. Through the local Lumado server with S3 storage the corresponding links took 0.47 s and 3.78 s. These samples exclude downstream media processing. Actual provider performance, system Keychain prompts, and live clipboard interaction remain unverified.
