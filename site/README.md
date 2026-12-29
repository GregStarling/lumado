# Lumado website

Run `node site/build.mjs` from the repository root with Node 22 or later. Only the generated `site/dist` directory goes to Firebase Hosting. The website has no runtime dependencies on the sharing service. The installer and its SHA-256 file come from the public GitHub release.

## Checks

The site reuses the server project's Playwright and axe dependencies. Run `npm ci --prefix server` if missing, then point `LUMADO_CHROMIUM` to Chrome or install Playwright Chromium from the server directory.

```sh
node site/build.mjs
node site/qa.mjs
node site/qa.mjs https://lumado.app
```

For a Mac release, update the version in `data.mjs` and the `/download` redirect in `firebase.json`. Pin Mac links to the Mac tag so a Windows release can ship independently. Compare the published DMG with the signed original and verify its checksum before deploying the site. Check the annual and one-time prices in `compare.mjs` against the linked vendor pages. Loom’s calculator defaults to monthly billing. Select one user and annual billing.

## Hosting

Use the Firebase CLI with the appropriate Google Cloud account. Check the active login and project before deploying. The production project and site ID are both `lumado-app`. From this directory run `firebase deploy --only hosting --project lumado-app`. Verify the apex, www redirect, /compare, /download, and 404 page. The Hosting release history retains previous versions for rollback.

## Images

The feature images use the signed Mac app’s isolated `--render-fixtures` workflow with fictional data. The sample booking, receipt and dashboard in the hero are illustrations. The lake photograph is [from Unsplash](https://unsplash.com/photos/a-lake-surrounded-by-mountains-and-trees-NwJ-bJk4VRE). The site serves all assets locally. The logo comes from the offline guide at build time. The guide and website use the camera bird from the Mac app.
