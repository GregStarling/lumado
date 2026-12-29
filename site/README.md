# Lumado website

Run `node site/build.mjs` from the repository root with Node 22 or later. Only the generated `site/dist` directory goes to Firebase Hosting. The website has no runtime dependencies on the sharing service. The installer and its SHA-256 file come from the public GitHub release.

## Checks

The site reuses the server project's Playwright and axe dependencies. Run `npm ci --prefix server` if missing, then point `LUMADO_CHROMIUM` to Chrome or install Playwright Chromium from the server directory.

```sh
node site/build.mjs
node site/qa.mjs
node site/qa.mjs https://lumado.app
```

For a Mac release, update the version in `data.mjs` and the `/download` redirect in `firebase.json`. Pin Mac links to the Mac tag so a Windows release can ship independently. Compare the published DMG with the signed original and verify its checksum before deploying the site. Check the annual and one-time prices in `data.mjs` against the linked vendor pages. Loom’s calculator defaults to monthly billing. Select one user and annual billing.

## Hosting

Use the Firebase CLI with the appropriate Google Cloud account. Check the active login and project before deploying. The production project and site ID are both `lumado-app`. From this directory run `firebase deploy --only hosting --project lumado-app`. Verify the apex, www redirect, /compare, /download, and 404 page. The Hosting release history retains previous versions for rollback.

## Images

The website uses the same bird as the Mac app and the offline guide. All images are served locally. The [lake photograph](https://unsplash.com/photos/a-lake-surrounded-by-mountains-and-trees-NwJ-bJk4VRE) in the fictional booking pages is the original site asset.

To refresh the images on a Mac, use the signed release, its Git tag, Xcode with Swift, `cwebp` and the browser dependencies above. After updating `siteMeta.version`, run from the repository root.

```sh
bash site/screenshots/render.sh /Applications/Lumado.app
node site/qa.mjs
```

The script checks the signature, version and build. The signed app renders Quick Capture, Spotlight, privacy review and recording with `--render-fixtures`. The script builds the tagged Mac source in a temporary directory. It opens six fictional pages in the real SwiftUI workspace, renders the comparison view and exports a labeled PNG through Lumado. It uses an isolated library and leaves the installed app and your captures alone.

Review the twelve WebP files, `site/screenshots/release.json` and the 1200 × 630 sharing image together. The manifest records the version, build, source commit, dimensions and checksums. A normal build rejects a different release version, a missing screenshot or a checksum mismatch. No Swift build is needed for everyday site edits.

The script also regenerates the sharing image from the built homepage. For a homepage-only design change, run `node site/build.mjs`, then `node site/screenshots/social.mjs` and build again before testing.
