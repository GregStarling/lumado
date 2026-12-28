const { execFileSync } = require('node:child_process')
const { build, releaseName, previewName } = require('../lib/version.cjs')
const setupName = (signed) => (signed ? releaseName() : previewName())
// makensis otherwise reads the script in the build machine's own code page.
function compilerArgs(signed) {
  const flag = process.platform === 'win32' ? '/' : '-'
  return [
    flag + 'INPUTCHARSET',
    'UTF8',
    flag + 'V2',
    flag + 'DVERSION=' + build,
    flag + 'DSETUP=' + setupName(signed),
    ...(signed ? [flag + 'DLUMADO_SIGNED'] : []),
    'scripts/setup.nsi',
  ]
}
// The Mac build of makensis crashes without a UTF-8 locale, as in a CI shell.
function compile(signed, options) {
  const env = process.platform === 'win32' ? process.env : { ...process.env, LC_ALL: 'C.UTF-8' }
  return execFileSync(process.env.MAKENSIS || 'makensis', compilerArgs(signed), { ...options, env })
}
module.exports = { setupName, compilerArgs, compile }
