# Signing Lumado for Windows

## Recommended route

Use Microsoft Artifact Signing Basic, organization validation, and a **Public Trust** certificate profile for the direct download from lumado.app. Confirm the legal publisher before enrollment. The current installer metadata says Active Brains LLC. Only use that name if it matches the business records. The public trust test profile is for development and its signatures have no public trust. [Microsoft trust models](https://learn.microsoft.com/azure/artifact-signing/concept-trust-models)

Basic lists at $9.99 per month for 5,000 signatures and $0.005 per extra signature. Each signed file consumes quota. Azure billing is separate from the Active Brains GCP account. The website and downloads can stay on GCP. [Microsoft pricing](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-change-sku)

## What the owner does

1. Use the business Microsoft Entra tenant and an Azure subscription authorized for the service. Confirm the subscription and cost before provisioning anything. Check that the organization's country qualifies for Public Trust. US organizations are listed. No account or certificate was purchased as part of this test. [Azure setup](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart)
2. Register Microsoft.CodeSigning, create an Artifact Signing account on Basic in a supported region, and assign the Artifact Signing Identity Verifier role to the business representative. Choose **Organization** and **Public** for validation. Use the exact registered company name, business identifier, address and company website. Prepare an individually monitored company email address and a different secondary address on the same domain. Use a shared address only for the secondary contact. [Validation requirements](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart)
3. The representative enters their name as printed on their government ID and completes personal and company verification with Microsoft. Submit documents only through Microsoft's flow. Allow several business days and watch for additional verification requests. [Microsoft identity and release guidance](https://learn.microsoft.com/windows/apps/package-and-deploy/code-signing-options)
4. When approved, create the **Public Trust** certificate profile. Grant the release identity **Artifact Signing Certificate Profile Signer** only on that profile. The setup handoff only needs the Azure account context, account name, region and profile name. Keep secrets and identification out of chat, build logs and the repository. [Microsoft signing integration](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations)

## Engineering work for the signed candidate

These are planned steps. The private preview is unsigned. There is no active signing workflow in the preview package script.

- Use a restricted Windows release runner and a short-lived workload identity. Install Microsoft's Artifact Signing Client Tools and matching x64 Windows SDK SignTool. Configure the metadata file using Endpoint, CodeSigningAccountName and CertificateProfileName. Use the endpoint for the chosen Azure region. [Microsoft SignTool integration](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations)
- Review the exact release artifacts, native dependency provenance, notices and corresponding sources before signing. Preserve valid upstream signatures. Inventory the FFmpeg helper, DLLs and native Node modules and approve any unsigned executables deliberately. Do not indiscriminately sign every dependency.
- In scripts/package.cjs, sign the final branded Lumado.exe **after** the icon and version edits and **before** the NSIS build. In scripts/setup.nsi sign the generated uninstaller with the NSIS !uninstfinalize hook and require a successful exit. Sign the completed installer last. Require a valid timestamp and verified publisher on every Lumado binary before emitting checksums. Do not fall back to unsigned output in a release job.
- Use SHA-256 and an RFC 3161 timestamp. A PowerShell invocation for a single reviewed binary follows. Supply the paths from the protected runner. The timestamp and metadata arguments follow [Microsoft's signing instructions](https://learn.microsoft.com/en-us/azure/artifact-signing/how-to-signing-integrations). The verification flags follow [SignTool documentation](https://learn.microsoft.com/en-us/windows/desktop/SecCrypto/signtool).

~~~powershell
& $SignTool sign /v /fd SHA256 /tr http://timestamp.acs.microsoft.com /td SHA256 /dlib $Dlib /dmdf $Metadata $File
if ($LASTEXITCODE -ne 0) { throw "Signing failed for $File" }
& $SignTool verify /pa /all /tw /v $File
if ($LASTEXITCODE -ne 0) { throw "Signature or timestamp verification failed for $File" }
$sig = Get-AuthenticodeSignature -LiteralPath $File
if ($sig.Status -ne "Valid" -or !$sig.TimeStamperCertificate) { throw "Untrusted or untimestamped file" }
if (!$ExpectedSubject -or $sig.SignerCertificate.Subject -ne $ExpectedSubject) { throw "Unexpected signer" }
~~~

- Run the existing payload verifier on the signed staging tree and extracted installer. Test the final signed setup through a normal browser download on clean Windows 11 x64 with default security settings. Recheck the installed app and uninstaller, cold launch, upgrade keeping the library, removal, and SHA-256 after download. Record any SmartScreen prompt verbatim. Signing identifies the publisher and does not guarantee an immediate reputation with SmartScreen. [Windows distribution guidance](https://learn.microsoft.com/windows/apps/package-and-deploy/code-signing-options)

If the organization is ineligible, price a publicly trusted code-signing certificate from a recognized certification authority or evaluate Store distribution. Retain the same installation and verification gates. [Microsoft signing alternatives](https://learn.microsoft.com/windows/apps/package-and-deploy/code-signing-options)
