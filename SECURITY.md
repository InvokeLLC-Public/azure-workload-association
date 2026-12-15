# Security

## Reporting a vulnerability

Please report it privately: use **Report a vulnerability** on this repository's Security tab, or email **hello@invokellc.com**. Please don't post it publicly. Include what you found,
how to reproduce it and the release you used. We'll confirm we've received it and keep you updated
until it's resolved.

## Verifying a release

Every release is published as an immutable GitHub release: once published, its files and tag can't
be changed or moved, and GitHub generates a release attestation.

- **In Azure Cloud Shell**, `(Get-FileHash ./Set-AzureWorkloadAssociation.ps1).Hash` must match the
  SHA-256 hash on the release page and in the release's `SHA256SUMS.txt`. If it doesn't, don't run
  the file; contact Invoke.
- **With the GitHub CLI**, confirm the release is immutable and the file you downloaded is an exact
  match:

  ```bash
  gh release verify v1.0.0 --repo InvokeLLC-Public/azure-workload-association
  gh release verify-asset v1.0.0 ./Set-AzureWorkloadAssociation.ps1 --repo InvokeLLC-Public/azure-workload-association
  ```

## How the scripts are built

Every change runs the checks in `tests/Run-Tests.ps1` in Windows PowerShell 5.1 and PowerShell 7.
Among other things, they confirm that the setup script never creates a password or federated
credential, never prints a token or certificate, removes its temporary certificate in a `finally`
block, and never signs in again once the association is made. Releases are built from a tagged
commit by GitHub Actions, which publishes the hashes.
