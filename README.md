<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/invoke-logo-dark.png">
  <img src="assets/invoke-logo.png" alt="Invoke" width="200">
</picture>

# Azure Workload Association

Tells Microsoft that **Invoke, LLC (partner ID 4043743)** is your partner for the Azure subscriptions
we help you with, using Microsoft's
[Partner Admin Link](https://learn.microsoft.com/azure/cost-management-billing/manage/link-partner-id).
It's how Microsoft recognizes our work together, so we can keep bringing Microsoft investment to your
projects.

**It gives Invoke no access, and no one can sign in as the identity it creates.**

## At a glance

| | |
|---|---|
| **Creates** | One app registration in your tenant, *Invoke Azure Workload Association (Partner ID 4043743)*, with no owners, API permissions or Microsoft Entra roles |
| **Role** | Contributor on the subscriptions you choose. Microsoft doesn't recognize read-only roles. |
| **Invoke's access** | None. Invoke receives only the IDs in the summary the script prints. |
| **Sign-in** | Once, during setup, with a one-hour certificate held in memory and then deleted. Never again. |
| **Other partners** | Not affected. It never replaces another partner's association. |
| **Your resources, data and billing** | Unchanged |
| **Time** | About ten minutes in Azure Cloud Shell |
| **To end it** | Run `Remove-AzureWorkloadAssociation.ps1`, or delete the app registration |

## Run it

You need Global, Application or Cloud Application Administrator, and Owner or User Access
Administrator on the subscriptions. Two admins can do it together.

1. Open [Azure Cloud Shell](https://shell.azure.com) and choose **PowerShell**.
2. Paste the **Run it** commands from the
   [latest release](https://github.com/InvokeLLC-Public/azure-workload-association/releases/latest).
   They download the script and delete it if its SHA-256 hash doesn't match the release.
3. Preview with `./Set-AzureWorkloadAssociation.ps1 -WhatIf`, then run
   `./Set-AzureWorkloadAssociation.ps1`.
4. Send the summary to your Invoke contact.

To add subscriptions later, run it again. That only needs Owner or User Access Administrator on them.

<details>
<summary>Options</summary>

| Option | Use it to |
|---|---|
| `-WhatIf` | See what would happen, without changing anything |
| `-SubscriptionId <id>,<id>` | Name the subscriptions instead of choosing from a list |
| `-AllSubscriptions` | Choose every enabled subscription |
| `-ManagementGroupId <id>` | Cover a management group, including subscriptions added to it later |

</details>

## For security teams

- **Review it first.** The scripts are plain PowerShell in this repository, and `-WhatIf` previews
  every change.
- **Verify what you run.** Releases are locked once published and list every file's SHA-256 hash.
  [SECURITY.md](SECURITY.md) shows how to verify a release, gives an alert query for any credential
  added to the identity, and explains how to report an issue privately.
- **Expect an "unused identity" finding.** That's by design: the identity only carries the
  association. Disabling or deleting it ends Microsoft's recognition.

## Questions

- **What does Microsoft see?** That you've associated Invoke with those subscriptions. No other data.
- **What does Invoke see?** The monthly Azure consumption of those subscriptions, by service, in
  Microsoft's partner reports. Not your resources, configuration or data.
- **Is this Microsoft 365 workload association?** No. That's a separate approval for Microsoft 365;
  this one is for Azure.

Anything else: hello@invokellc.com

---

&copy; 2026 Invoke, LLC &middot; [invokellc.com](https://www.invokellc.com) &middot; [License](LICENSE)
