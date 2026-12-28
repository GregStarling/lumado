// package.json is the only place a Windows version is written down.
// '1.0.1-win.6' becomes the four-part PE version 1.0.1.6.
const { version } = require('../package.json')
const build = version.replace('-win.', '.')
if (!/^\d{1,5}(\.\d{1,5}){3}$/.test(build)) throw Error('Use a version like 1.0.1-win.6 in package.json.')
// The update check only offers this exact name. Unsigned builds never use it.
const releaseName = (v = build) => 'Lumado-Windows-x64-' + v + '.exe'
const previewName = (v = build) => 'Lumado-Windows-x64-' + v + '-Preview.exe'
module.exports = { build, parts: build.split('.').map(Number), releaseName, previewName }
