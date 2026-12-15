## Run it

In [Azure Cloud Shell](https://shell.azure.com) (PowerShell), paste these lines. They download the
setup script and check that it's exactly this release's file; if it isn't, they delete it.

```powershell
$file = 'Set-AzureWorkloadAssociation.ps1'
Invoke-WebRequest "https://github.com/@REPO@/releases/download/@TAG@/$file" -OutFile $file
if ((Get-FileHash $file).Hash -eq '@SET_HASH@') { 'The file matches release @TAG@.' } else { Remove-Item $file; throw 'The file does not match release @TAG@, so it was deleted. Contact Invoke.' }
```

Then preview every change without making any, and run it:

```powershell
./Set-AzureWorkloadAssociation.ps1 -WhatIf
./Set-AzureWorkloadAssociation.ps1
```

Choose the subscriptions, review the plan, enter **Y** and send the summary to your Invoke contact.

## End it

```powershell
$file = 'Remove-AzureWorkloadAssociation.ps1'
Invoke-WebRequest "https://github.com/@REPO@/releases/download/@TAG@/$file" -OutFile $file
if ((Get-FileHash $file).Hash -eq '@REMOVE_HASH@') { 'The file matches release @TAG@.' } else { Remove-Item $file; throw 'The file does not match release @TAG@, so it was deleted. Contact Invoke.' }
./Remove-AzureWorkloadAssociation.ps1
```

## SHA-256

| File | SHA-256 |
|---|---|
| Set-AzureWorkloadAssociation.ps1 | `@SET_HASH@` |
| Remove-AzureWorkloadAssociation.ps1 | `@REMOVE_HASH@` |

This release is immutable: its files can't be changed after publication. See
[SECURITY.md](https://github.com/@REPO@/blob/@TAG@/SECURITY.md) to verify it with the GitHub CLI, and
the [changelog](https://github.com/@REPO@/blob/@TAG@/CHANGELOG.md) for what changed.
