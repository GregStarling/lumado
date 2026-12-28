// Only invoked by the opt-in Windows packaging path and its NSIS hook.
const fs = require('node:fs')
const path = require('node:path')
const { execFileSync } = require('node:child_process')

function checkMetadata(meta) {
  if (!/^https:\/\/[a-z0-9]+\.codesigning\.azure\.net\/?$/.test(meta?.Endpoint ?? ''))
    throw Error('Use the Microsoft Artifact Signing HTTPS endpoint for the account region.')
  for (const field of ['CodeSigningAccountName', 'CertificateProfileName']) {
    if (typeof meta[field] !== 'string' || !meta[field].trim()) throw Error('Missing ' + field)
  }
}

function configuration(signing = false) {
  if (process.platform !== 'win32' || process.arch !== 'x64')
    throw Error('Signed packages require a Windows x64 release host. No signing request was made.')
  function file(key) {
    const value = process.env[key]
    if (!value || !path.isAbsolute(value) || !fs.existsSync(value) || !fs.statSync(value).isFile())
      throw Error('Set ' + key + ' to an absolute file path.')
    return value
  }
  const tool = file('LUMADO_SIGNTOOL')
  const subject = process.env.LUMADO_SIGNING_SUBJECT?.trim()
  if (!subject) throw Error('Set LUMADO_SIGNING_SUBJECT to the approved full certificate subject.')
  const powershell = path.join(process.env.SystemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe')
  if (!fs.existsSync(powershell)) throw Error('Windows PowerShell is required for publisher checks.')
  if (!signing) return { tool, subject, powershell }
  const dlib = file('LUMADO_SIGNING_DLIB')
  const metadata = file('LUMADO_SIGNING_METADATA')
  checkMetadata(JSON.parse(fs.readFileSync(metadata, 'utf8').replace(/^\uFEFF/, '')))
  return { tool, subject, powershell, dlib, metadata }
}

// Pass paths as environment values, never interpolate them into PowerShell.
const inspect = [
  "$ErrorActionPreference = 'Stop'",
  '$s = Get-AuthenticodeSignature -LiteralPath $env:LUMADO_VERIFY_FILE',
  '[Console]::OutputEncoding = [Text.Encoding]::UTF8',
  '@{Status=$s.Status.ToString(); Timestamp=($null -ne $s.TimeStamperCertificate); Subject=$s.SignerCertificate.Subject; Publisher=$s.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName,$false)} | ConvertTo-Json -Compress',
].join('\n')

function verifier(config, run = execFileSync) {
  function verify(file) {
    const target = path.resolve(file)
    // SignTool exits nonzero for warnings too. /tw makes a missing timestamp a warning.
    run(config.tool, ['verify', '/pa', '/all', '/tw', '/v', target], { stdio: 'inherit' })
    const data = JSON.parse(
      run(config.powershell, ['-NoProfile', '-NonInteractive', '-Command', inspect], {
        env: { ...process.env, LUMADO_VERIFY_FILE: target },
        encoding: 'utf8',
      }).replace(/^\uFEFF/, ''),
    )
    if (data.Status !== 'Valid' || data.Timestamp !== true)
      throw Error('Invalid or untimestamped signature on ' + path.basename(target))
    if (data.Subject !== config.subject || data.Publisher?.toLowerCase() !== 'active brains llc')
      throw Error('Unexpected publisher on ' + path.basename(target))
  }

  function sign(file) {
    if (!config.dlib || !config.metadata) throw Error('Signing configuration is required.')
    run(
      config.tool,
      [
        'sign',
        '/v',
        '/fd',
        'SHA256',
        '/tr',
        'http://timestamp.acs.microsoft.com',
        '/td',
        'SHA256',
        '/dlib',
        config.dlib,
        '/dmdf',
        config.metadata,
        path.resolve(file),
      ],
      { stdio: 'inherit' },
    )
    verify(file)
  }
  return { verify, sign }
}

module.exports = { configuration, checkMetadata, verifier }
if (require.main === module) {
  const [action, ...args] = process.argv.slice(2)
  if (action === 'check' && !args.length) {
    configuration(true)
    console.log('Local signing inputs present. No authentication, permission or trust test was run.')
  } else if (action === 'uninstaller' && args.length === 1) {
    verifier(configuration(true)).sign(args[0])
  } else {
    throw Error('Use check for preflight. The uninstaller command is reserved for NSIS.')
  }
}
