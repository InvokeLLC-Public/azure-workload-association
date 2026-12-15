# Azure Workload Association with Invoke

Azure Workload Association tells Microsoft that **Invoke, LLC (Microsoft partner ID 4043743)** is your
partner for the Azure subscriptions we help you with. Microsoft calls it **Partner Admin Link**. It's
how Microsoft recognizes the impact of our work together, and it's what lets Invoke keep bringing
Microsoft investment to your projects.

One of your Azure admins sets it up by running a script from this repository in Azure Cloud Shell.
**It gives Invoke no access to your environment, and no one can sign in as the identity it creates.**

## What the script does

1. **You choose the subscriptions.** The script lists your subscriptions and labels the ones running
   workloads we often help with: Copilot billing, Azure AI, Microsoft Sentinel, Defender for Cloud
   and Azure Virtual Desktop. Any subscription that can't take the role right now, such as one
   Microsoft froze for inactivity, is skipped and listed with the reason.
2. **It creates one identity** in your tenant, *Invoke Azure Workload Association (Partner ID
   4043743)*: a single-tenant app registration and service principal with no owners, API
   permissions, redirect URIs or Microsoft Entra roles.
3. **It assigns the Contributor role** on the subscriptions you chose. Microsoft only recognizes
   partners through roles that can make changes; read-only roles don't count. The script refuses
   roles that can grant access to others.
4. **It associates the identity with partner ID 4043743.** Microsoft only lets an identity link
   itself, so the identity signs in once, using a certificate created in memory that's valid for an
   hour. The private key is never saved or shown. The script never replaces another partner's
   association.
5. **It removes every credential** and checks that no passwords, certificates, federated credentials
   or owners remain. Later runs, to add subscriptions, only add the role; the identity never signs in
   again.
6. **It prints a summary** of IDs to send to your Invoke contact. None of it is secret.

## What it doesn't do

- **It gives Invoke no access.** The script runs under your admin's account, in your Cloud Shell.
  Invoke receives only the IDs in the summary.
- **It doesn't change your users, other apps, resources, data or billing.**
- **It doesn't affect other partners.** Several partners can be associated with the same
  subscription.

## Run it

You need an admin who can register applications (Global Administrator, Application Administrator or
Cloud Application Administrator) and assign roles on the subscriptions (Owner, User Access
Administrator or Role Based Access Control Administrator). Two admins can do it together.

1. Open [Azure Cloud Shell](https://shell.azure.com) and choose **PowerShell**.
2. Open the [latest release](https://github.com/InvokeLLC-Public/azure-workload-association/releases/latest)
   and copy its **Run it** commands. They download the script and check its SHA-256 hash against the
   release; if it doesn't match, they delete the file. They look like this:

   ```powershell
   $file = 'Set-AzureWorkloadAssociation.ps1'
   Invoke-WebRequest "https://github.com/InvokeLLC-Public/azure-workload-association/releases/download/v1.0.0/$file" -OutFile $file
   if ((Get-FileHash $file).Hash -eq '<SHA-256 from the release page>') { 'The file matches the release.' } else { Remove-Item $file; throw 'The file does not match the release, so it was deleted. Contact Invoke.' }
   ```

3. Preview every change without making any: `./Set-AzureWorkloadAssociation.ps1 -WhatIf`
4. Run `./Set-AzureWorkloadAssociation.ps1`, choose the subscriptions, review the plan and enter
   **Y**.
5. Send the summary to your Invoke contact.

| Option | Use it to |
|---|---|
| `-WhatIf` | See exactly what would happen, without changing anything. |
| `-SubscriptionId <id>,<id>` | Name the subscriptions instead of choosing from the list. |
| `-AllSubscriptions` | Associate every enabled subscription without being asked. |
| `-ManagementGroupId <id>` | Associate a management group, so subscriptions added to it later are included. |

To add subscriptions later, run the script again. Once the association is made, later runs only need
Owner or User Access Administrator on the new subscriptions.

## End it

Run `Remove-AzureWorkloadAssociation.ps1` from the same release, or delete the app registration in
Microsoft Entra ID. Microsoft stops recognizing Invoke as soon as the identity is gone.

## For your security team

- **Review it first.** The scripts are plain PowerShell, and `-WhatIf` previews every change.
- **Check what you run.** Each release is immutable: its files can't be changed after publication.
  The release page lists the SHA-256 hash of every file, and GitHub publishes a release attestation.
  See [SECURITY.md](SECURITY.md) for how to verify a release.
- **Find the identity.** Microsoft Entra admin center > App registrations > All applications >
  *Invoke Azure Workload Association (Partner ID 4043743)*. Its notes explain its purpose. On each
  subscription, it appears under Access control (IAM) > Role assignments.
- **Know who could misuse it.** No one can sign in as it. As with any app in your tenant, an admin
  with Global Administrator, Application Administrator or Cloud Application Administrator could add a
  credential later. That's recorded in your audit log, and this Microsoft Sentinel or Log Analytics
  query finds it:

  ```kusto
  AuditLogs
  | where OperationName has "Certificates and secrets management"
      or OperationName in ("Add service principal credentials", "Add owner to application", "Add owner to service principal")
  | where TargetResources has "Invoke Azure Workload Association"
  ```

- **Expect an "unused identity" finding.** Security tools may flag the identity as unused or
  over-privileged. It's unused by design: it exists only to carry the association. If it's disabled
  or deleted, Microsoft stops recognizing Invoke for those subscriptions.
- **Report a security issue** as described in [SECURITY.md](SECURITY.md).

## Questions

| Question | Answer |
|---|---|
| Does Invoke get access to our environment? | No. Invoke receives only the IDs in the summary. |
| Did we just remove another partner? | No. The script creates a new identity just for Invoke. Other partners' associations aren't touched. |
| Does it change our resources, data or billing? | No. It adds one identity, a role assignment on each subscription you choose, and the association. |
| What does Microsoft see? | That you've associated Invoke with those subscriptions. Microsoft doesn't collect any additional data about your environment. |
| What does Invoke see? | Microsoft's partner reports show Invoke the monthly Azure consumption of the associated subscriptions, by service. We don't see your resources, configuration or data. |
| Is this the same as Microsoft 365 workload association? | No. That's a separate approval for Microsoft 365 workloads. This one is for Azure. |

Microsoft decides what it invests. Association is how Microsoft recognizes the partner helping you.

---

Copyright (c) 2026 Invoke, LLC. See [LICENSE](LICENSE).
