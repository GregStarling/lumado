# Verifying Glint updates

## Local check

Build the universal app on macOS, then run the test against its ZIP. Leave both update environment variables unset for this check.

```sh
./scripts/build-app.sh
python3 scripts/check-updater.py
```

The last line should read `PASS signed loopback update probe`. Rebuild the ZIP if the test reports missing settings. The script reads the packaged files, so editing the source plist alone cannot fix a stale build.

The test verifies the original bundle signature, checks that the Intel and Apple silicon executables both reference Sparkle's updater controller and checks the three required feed settings. It then makes two temporary copies with a unique bundle identifier and synthetic build numbers 1 and 2. Those numbers are independent of Glint’s actual version.

The test runs Sparkle from the extracted ZIP on the current Mac. The fixture uses a fresh in-memory Ed25519 key and serves only the appcast and update archive on `127.0.0.1`. No production feed, signing account or Keychain item is needed. The script leaves the original ZIP and app unchanged and removes its test files when it exits.

| Step | Required result |
| --- | --- |
| Offer an unsigned feed | Sparkle rejects the signature check. |
| Sign a feed for a different app | Sparkle rejects the bundle identifier. |
| Offer the matching signed feed to build 1 | Sparkle reports successful signature validation and selects build 2. |
| Fetch the selected archive | URLSession downloads the exact enclosure. CryptoKit verifies its signature and the test checks the byte count before extraction. The extracted app passes deep, strict code signature verification. |
| Check the extracted build | Sparkle verifies the feed again and reports that build 2 is current. |

## Distribution check

The local probe uses Sparkle’s information-only API. It never launches Glint, starts Sparkle’s installer or exercises the Settings button. Keep the distribution check open until a signed upgrade has succeeded on a test Mac.

1. Configure `GLINT_UPDATE_FEED` with the approved HTTPS appcast URL and `GLINT_UPDATE_PUBLIC_KEY` with the corresponding base64 Ed25519 public key. Keep the private key out of the app and repository.
2. Prepare two Developer ID signed, notarized and stapled builds using the same bundle identifier. Increase `CFBundleVersion` for the second build. Verify the nested code and both bundles before packaging.
3. Sign the final ZIP and the appcast. Include `<sparkle:bundleIdentifier>app.glint.desktop</sparkle:bundleIdentifier>` in the feed's `<channel>` and the final ZIP’s URL, size and signature in the enclosure. Use a controlled staging feed for the test.
4. Launch the earlier build on the test Mac, create a sample, then check for updates in Settings. Accept the update. Verify the replacement and relaunch, the installed version, code signature, preserved sample and settings, and a second check showing the app is current.
