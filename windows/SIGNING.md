# Signing Lumado for Windows

## While approval is pending

Active Brains LLC is awaiting Microsoft approval. Keep the existing application and follow any verification requests in Microsoft’s portal. The existing private preview is unsigned. No Azure signing attempt has run.

## Recommended route

Use Microsoft Artifact Signing Basic, organization validation, and a **Public Trust** certificate profile for the direct download from lumado.app. Confirm the legal publisher before enrollment. The current installer metadata says Active Brains LLC. Only use that name if it matches the business records. The public trust test profile is for development and its signatures have no public trust. [Microsoft trust models](https://learn.microsoft.com/azure/artifact-signing/concept-trust-models)

Basic lists at $9.99 per month for 5,000 signatures and $0.005 per extra signature. Each signed file consumes quota. Azure billing is separate from the Active Brains GCP account. The website and downloads can stay on GCP. [Microsoft pricing](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-change-sku)

## Enrollment reference

1. Use the business Microsoft Entra tenant and an Azure subscription authorized for the service. Confirm the subscription and cost before provisioning anything. Check that the organization's country qualifies for Public Trust. US organizations are listed. No account or certificate was purchased as part of this test. [Azure setup](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart)
2. Register Microsoft.CodeSigning, create an Artifact Signing account on Basic in a supported region, and assign the Artifact Signing Identity Verifier role to the business representative. Choose **Organization** and **Public** for validation. Use the exact registered company name, business identifier, address and company website. Prepare an individually monitored company email address and a different secondary address on the same domain. Use a shared address only for the secondary contact. [Validation requirements](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart)
3. The representative enters their name as printed on their government ID and completes personal and company verification with Microsoft. Submit documents only through Microsoft's flow. Allow several business days and watch for additional verification requests. [Microsoft identity and release guidance](https://learn.microsoft.com/windows/apps/package-and-deploy/code-signing-options)

## After approval

1. In Azure, use the approved organization identity to create a **Public Trust** certificate profile for direct downloads. Review the certificate subject preview. Check that the publisher matches Active Brains LLC before proceeding. [Microsoft profile creation](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart)
2. On the approved profile, grant **Artifact Signing Certificate Profile Signer** to the dedicated release identity. Keep identification documents, tokens and credentials inside Microsoft and the protected runner. Use short-lived authentication. [Microsoft integration](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations)
3. Keep the exact signing account name, regional endpoint, profile name and approved certificate subject available to the release operator. No private key needs to be copied.

## Private candidate build

Use a clean Windows x64 workspace on a trusted release runner. Install the project build dependencies in windows/README.md, the Windows SDK x64 SignTool, Windows PowerShell, and Microsoft's matching x64 Artifact Signing client and runtime. Configure a metadata JSON file **outside the repository**. Replace the example values with the actual account values. Use the endpoint that corresponds to the account's region. [Microsoft client tools, metadata and endpoints](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations)

~~~json
{
  "Endpoint": "https://eus.codesigning.azure.net/",
  "CodeSigningAccountName": "example-account",
  "CertificateProfileName": "example-profile"
}
~~~

Set these variables in the release environment. Use absolute file paths.

| Variable | Value |
| --- | --- |
| LUMADO_SIGNTOOL | Windows SDK x64 signtool.exe |
| LUMADO_SIGNING_DLIB | Matching x64 Azure.CodeSigning.Dlib.dll |
| LUMADO_SIGNING_METADATA | Path to the metadata JSON |
| LUMADO_SIGNING_SUBJECT | Exact approved full certificate subject as represented by Windows, including the other validated fields |
| MAKENSIS and SEVENZIP | Paths to the NSIS compiler and 7-Zip executable |

Run these local readiness checks from the windows directory. They do not request a signature. The preflight checks the host, files and metadata. Azure access and publisher trust are only checked during actual signing.

~~~powershell
npm ci
if ($LASTEXITCODE -ne 0) { throw "Dependency installation failed" }
node scripts/signing.cjs check
if ($LASTEXITCODE -ne 0) { throw "Signing preflight failed" }
~~~

Review the source revision, native dependencies, redistribution rights, notices and corresponding source. Keep upstream vendor signatures intact. Use a trusted checkout with no concurrent builds. After approval and authorization to sign, run the following in the same workspace. A successful run requests signatures on three executables through Microsoft. No release is published automatically.

~~~powershell
npm run package:signed
if ($LASTEXITCODE -ne 0) { throw "Signing or packaging failed" }
npm run verify:signed
if ($LASTEXITCODE -ne 0) { throw "Signed candidate verification failed" }
~~~

The explicit command signs Lumado.exe after branding, then signs Uninstall.exe through the [NSIS uninstaller hook](https://nsis.sourceforge.io/Docs/Chapter5.html#uninstfinalize) before embedding it. It signs the final setup executable last. SignTool uses SHA-256, an RFC 3161 timestamp, and verify /pa /all /tw. The verifier rejects nonzero exits, invalid trust, absent timestamps, unexpected publisher names or mismatched certificate subjects. It checks the extracted copies of both inner binaries and compares the packaged payloads to staging. [SignTool reference](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool)

Only after verification does the build promote the pending directory to dist/signed with the installer and final SHA-256 file. Existing signed or pending directories cause the next attempt to stop. Preserve prior outputs and use a fresh workspace. Never distribute a failed attempt, anything under dist/signed-pending or the ordinary unsigned dist output.

## Validation still required

The local suite passed 19 tests. The unsigned build verified 3,898 payload files. Signing tests cover metadata validation, simulated signer responses, missing timestamps, wrong publishers, failed subprocesses, unsupported hosts, and a real NSIS compile with a dummy payload and a test hook. The hook failure stopped compilation. A successful hook produced an identical uninstaller after extraction. These tests did not sign any file.

Test the final signed setup through a normal browser download on clean Windows 11 x64 with default security settings. Recheck the installed app and uninstaller, cold launch, upgrade keeping the library, removal, and SHA-256 after download. Record any SmartScreen prompt verbatim. Signing identifies the publisher and does not guarantee an immediate reputation with SmartScreen. [Windows distribution guidance](https://learn.microsoft.com/windows/apps/package-and-deploy/code-signing-options)

If the organization is ineligible, price a publicly trusted code-signing certificate from a recognized certification authority or evaluate Store distribution. Retain the same installation and verification gates. [Microsoft signing alternatives](https://learn.microsoft.com/windows/apps/package-and-deploy/code-signing-options)

## Windows release discovery

The manual update check uses the public [repository releases](https://github.com/GregStarling/lumado/releases) through GitHub’s [list releases API](https://docs.github.com/en/rest/releases/releases#list-releases). For a future authorized Windows release, use the numeric four-part PE version in the tag `windows-vA.B.C.D`. `npm run package:signed` already names the installer `Lumado-Windows-x64-A.B.C.D.exe` and its matching digest file `Lumado-Windows-x64-A.B.C.D.exe.sha256`. The checksum record uses the same filename. Unsigned builds end in `-Preview.exe`, which the update check never offers. Verify the file and its SHA-256 before any release.

Only the newest 100 release entries are examined. The UI offers the release page only if a newer, non-draft, non-prerelease entry has both matching assets with completed uploads. Availability does not authenticate the assets. The application neither downloads nor executes an installer. The signing and acceptance steps above still apply. Never repurpose an unsigned preview as a public update.
