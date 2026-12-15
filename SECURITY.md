# Security

## Reporting a vulnerability

Please report it privately: use **Report a vulnerability** on this repository's Security tab, or
email **hello@invokellc.com**. Please don't post it publicly. Include what you found, how to
reproduce it and the release you used. We'll confirm we've received it and keep you updated until
it's resolved.

## Verifying a release

Every release is published as an immutable GitHub release: once published, its files and tag can't
be changed or moved, and GitHub generates a release attestation.

- **In Azure Cloud Shell**, the commands on the release page check the downloaded script's SHA-256
  hash and delete it if it doesn't match. You can also check it yourself:
  `(Get-FileHash ./Set-AzureWorkloadAssociation.ps1).Hash` must match the hash on the release page
  and in the release's `SHA256SUMS.txt`. If it doesn't, don't run the file; contact Invoke.
- **With the GitHub CLI**, confirm the release is immutable and the file you downloaded is an exact
  match (replace the version with the one you downloaded):

  ```bash
  gh release verify v1.0.1 --repo InvokeLLC-Public/azure-workload-association
  gh release verify-asset v1.0.1 ./Set-AzureWorkloadAssociation.ps1 --repo InvokeLLC-Public/azure-workload-association
  ```

## Finding the identity

Microsoft Entra admin center > App registrations > All applications >
*Invoke Azure Workload Association (Partner ID 4043743)*. Its notes explain its purpose. On each
subscription, it appears under Access control (IAM) > Role assignments.

## Who could misuse it

No one can sign in as the identity: when the script finishes, it has no passwords, certificates,
federated credentials or owners, and the script checks that. As with any app in your tenant, an admin
with Global Administrator, Application Administrator or Cloud Application Administrator could add a
credential later. That's recorded in your audit log, and this Microsoft Sentinel or Log Analytics
query finds it:

```kusto
AuditLogs
| where OperationName has "Certificates and secrets management"
    or OperationName in ("Add service principal credentials", "Add owner to application", "Add owner to service principal")
| where TargetResources has "Invoke Azure Workload Association"
```

## How the scripts are built

Every change runs the checks in `tests/Run-Tests.ps1` in Windows PowerShell 5.1 and PowerShell 7.
Among other things, they confirm that the setup script never creates a password or federated
credential, never prints a token or certificate, removes its temporary certificate in a `finally`
block, and never signs in again once the association is made. Releases are built from a tagged
commit by GitHub Actions, which publishes the hashes.
