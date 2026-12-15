# Changelog

## v1.0.1

Documentation only: a shorter README with an at-a-glance summary and Invoke's logo, and the security
details moved to SECURITY.md. The scripts are unchanged and have the same SHA-256 hashes as v1.0.0.

## v1.0.0

First public release.

- `Set-AzureWorkloadAssociation.ps1` creates a credential-less identity, assigns Contributor on the
  subscriptions you choose and associates it with Invoke's partner ID, 4043743. It never replaces
  another partner's association, skips subscriptions that can't take the role (such as ones Microsoft
  froze for inactivity) and verifies that no credentials or owners remain.
- Later runs only add the role; the identity never signs in again.
- `Remove-AzureWorkloadAssociation.ps1` removes the identity's role assignments and deletes it.
