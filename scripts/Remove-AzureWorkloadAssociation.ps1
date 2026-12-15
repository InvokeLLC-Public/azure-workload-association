<#
.SYNOPSIS
    Ends Azure Workload Association with Invoke.

.DESCRIPTION
    Removes every role assignment of the "Invoke Azure Workload Association (Partner ID 4043743)"
    identity, then deletes its app registration and service principal. Microsoft stops recognizing
    Invoke for your subscriptions once the identity is gone. Nothing else changes.

    Run it in Azure Cloud Shell (PowerShell) as an admin who can delete app registrations and remove
    role assignments.

.PARAMETER ClientId
    The identity's client ID, if the app registration was renamed. Otherwise it's found by name.

.PARAMETER Force
    Skip the confirmation prompt.

.EXAMPLE
    ./Remove-AzureWorkloadAssociation.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$ClientId,
    [string]$DisplayName = 'Invoke Azure Workload Association (Partner ID 4043743)',
    [switch]$Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$env:SuppressAzurePowerShellBreakingChangeWarnings = 'true'
$AppTag = 'InvokeAzureWorkloadAssociation'

$context = Get-AzContext
if ($null -eq $context -or $null -eq $context.Account) { throw 'You are not signed in to Azure. Cloud Shell signs you in automatically; elsewhere run Connect-AzAccount.' }
$tenantId = [string]$context.Tenant.Id

if ($ClientId) {
    $app = Get-AzADApplication -ApplicationId $ClientId -ErrorAction SilentlyContinue
} else {
    $app = @(Get-AzADApplication -DisplayName $DisplayName -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ -and @($_.Tag) -contains $AppTag }) | Select-Object -First 1
}
if ($null -eq $app) { Write-Host 'No Azure Workload Association identity found. Nothing to remove.'; return }
$sp = Get-AzADServicePrincipal -ApplicationId $app.AppId -ErrorAction SilentlyContinue

# Find the identity's role assignments, including any at management group scope.
$assignments = @()
if ($null -ne $sp) {
    $rows = @()
    if (Get-Command Search-AzGraph -ErrorAction SilentlyContinue) {
        try {
            $query = "authorizationresources | where type =~ 'microsoft.authorization/roleassignments' | where tostring(properties.principalId) =~ '$($sp.Id)' | project id, scope = tostring(properties.scope)"
            $result = Search-AzGraph -Query $query -UseTenantScope -First 1000 -ErrorAction Stop
            $rows = if ($null -ne $result -and $result.PSObject.Properties['Data']) { @($result.Data) } else { @($result) }
        } catch { $rows = @() }
    }
    foreach ($row in $rows) { if ($null -ne $row) { $assignments += [pscustomobject]@{ Id = [string]$row.id; Scope = [string]$row.scope } } }
    if ($assignments.Count -eq 0) {
        foreach ($subscription in @(Get-AzSubscription -TenantId $tenantId -WarningAction SilentlyContinue -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Enabled' })) {
            foreach ($a in @(Get-AzRoleAssignment -ObjectId $sp.Id -Scope "/subscriptions/$($subscription.Id)" -ErrorAction SilentlyContinue -WarningAction SilentlyContinue | Where-Object { $null -ne $_ -and $_.ObjectId -eq $sp.Id })) {
                $assignments += [pscustomobject]@{ Id = [string]$a.RoleAssignmentId; Scope = [string]$a.Scope }
            }
        }
    }
    $assignments = @($assignments | Sort-Object Id -Unique)
}

Write-Host ''
Write-Host 'End Azure Workload Association with Invoke' -ForegroundColor Cyan
Write-Host "  Tenant        $tenantId"
Write-Host "  Identity      $($app.DisplayName) (client ID $($app.AppId))"
foreach ($a in $assignments) { Write-Host "  Role on       $($a.Scope)" }
if ($assignments.Count -eq 0) { Write-Host '  Roles         none found' }

if ($WhatIfPreference) { Write-Host ''; Write-Host 'WhatIf: nothing was changed.'; return }
if (-not $Force -and -not $PSCmdlet.ShouldContinue('Remove these role assignments and delete the identity?', 'Azure Workload Association with Invoke')) {
    Write-Host 'Nothing was changed.'
    return
}

foreach ($a in $assignments) {
    $response = Invoke-AzRestMethod -Method DELETE -Path "$($a.Id)?api-version=2022-04-01"
    if ($response.StatusCode -ge 300 -and $response.StatusCode -ne 404) { throw "Couldn't remove the role on $($a.Scope) (HTTP $($response.StatusCode)). Remove it in the Azure portal, then run this script again." }
    Write-Host "  Removed the role on $($a.Scope)" -ForegroundColor Green
}
Remove-AzADApplication -ObjectId $app.Id -ErrorAction Stop
Write-Host '  Deleted the app registration and its service principal.' -ForegroundColor Green
Write-Host ''
Write-Host 'Done. Azure Workload Association with Invoke has ended.'
