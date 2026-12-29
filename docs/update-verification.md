# Verifying Lumado updates

## In-app update

Choose **Check for Updates…** in the Lumado menu, Settings, Quick Capture’s **More (…)** menu or the camera bird’s right-click menu. The published 1.0.2 build predates this command and needs a manual upgrade to the first release containing it.

Sparkle checks the signed feed on demand. **Update** authorizes both installation and relaunch for this attempt. macOS may still ask for authorization. **Not Now** declines the download. An active screenshot, recording, trim or export blocks installation. If one starts during the download, Lumado cancels the prepared installation. Finish the task and check again.

Run `swift test --filter UpdateCheckTests` for the decision and fallback tests. An unbundled development build or a feed download failure uses a read-only GitHub lookup. Only a stable `vX.Y.Z` release with an uploaded `Lumado-X.Y.Z.dmg` qualifies. **View Release** opens the specific tag for manual installation. Signature errors and failures after download begins stay with Sparkle.

## Local Sparkle check

Build the app on an Apple silicon Mac, then run the test against its ZIP. Leave both update environment variables unset for this check.

```sh
./scripts/build-app.sh
python3 scripts/check-updater.py --install
```

The last line should read `PASS signed loopback update probe`. Rebuild the ZIP if the test reports missing settings. The script reads the packaged files, so editing the source plist alone cannot fix a stale build.

The test verifies the original bundle signature, checks every bundled executable for arm64-only packaging, checks the executable references Sparkle’s updater and user driver, and verifies the feed settings. It then makes two temporary copies with a unique bundle identifier and synthetic build numbers 1 and 2. Those numbers are independent of Lumado’s actual version.

The test runs Sparkle from the extracted ZIP on the current Mac. The fixture uses a fresh in-memory Ed25519 key and serves only the appcast and update archive on `127.0.0.1`. No production feed, signing account or Keychain item is needed. The script leaves the original ZIP and app unchanged and removes its test files when it exits.

| Step | Required result |
| --- | --- |
| Offer an unsigned feed | Sparkle rejects the signature check. |
| Sign a feed for a different app | Sparkle rejects the bundle identifier. |
| Offer the matching signed feed to build 1 | Sparkle reports successful signature validation and selects build 2. |
| Fetch the selected archive | URLSession downloads the exact enclosure. CryptoKit verifies its signature and the test checks the byte count before extraction. The extracted app passes deep, strict code signature verification. |
| Check the extracted build | Sparkle verifies the feed again and reports that build 2 is current. |

## Local installer rehearsal

With `--install`, the script also launches a disposable background app through Launch Services. It replaces the main executable **in the two temporary copies** with a small test host linked to Lumado’s library, artwork and update driver. It uses the packaged Sparkle framework. The test simulates one click on the driver’s **Update** alert. It fails on a second prompt. Sparkle quits build 1, installs build 2 and relaunches it at the original path. The script checks the new process ID, signature, item ID, saved preference, editable Spotlight geometry, rendered pixels and second update check. Allow about a minute and run in a logged-in macOS session. No capture permissions are required. Omit the flag to run only the information and archive checks.

The two builds use the same library schema. This proves the installer round trip on a disposable host. The shipped app’s Settings button, a migration across different schemas and distribution signing remain separate checks.

## Prepare a Mac release

The public feed is `https://github.com/GregStarling/lumado/releases/latest/download/appcast.xml`. The matching Sparkle public key is in `Resources/Info.plist`. The private key belongs to the `app.lumado.desktop` Sparkle account in the release Mac’s Keychain. Preserve that key across releases and keep its backup outside the repository. Use Sparkle’s [key management instructions](https://sparkle-project.org/documentation/) when moving signing to another Mac.

1. Increase both `CFBundleVersion` and `CFBundleShortVersionString`. Use the release checkout with both update environment overrides unset. Prepare and verify the Developer ID signed, notarized and stapled app and disk image.
2. Run `python3 scripts/beta/updates.py "$stage"` from the same checkout. The staging directory must contain the stapled `Lumado.app`. The script checks the release identity and key, archives the stapled app, runs Sparkle’s [appcast generator](https://sparkle-project.org/documentation/publishing/), and verifies both signatures and the download metadata. It writes `updates/appcast.xml` and `updates/Lumado-X.Y.Z.zip` locally. The ZIP submitted to Apple predates stapling.
3. For an approved publication, include both generated files unchanged alongside the DMG and checksum in the same GitHub release tagged `vX.Y.Z`. Ensure the stable Mac release is marked latest. Verify the public feed and versioned archive match the staged bytes.

## Distribution check

Test two Developer ID signed builds on a test Mac. For a private staging feed, set `LUMADO_UPDATE_FEED` and `LUMADO_UPDATE_PUBLIC_KEY` together on the test build. The public release scripts reject altered plists. Create a sample and edit it on the earlier build. Click **Update** once. Verify the new process, version, signature, saved edits, preferences and second check reporting the app current. Keep this distribution check separate from the local installer rehearsal.
