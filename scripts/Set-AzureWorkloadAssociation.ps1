<#
.SYNOPSIS
    Sets up Azure Workload Association with Invoke for the Azure subscriptions Invoke helps you with,
    so Microsoft recognizes that work and Invoke can bring Microsoft investment to your projects.

.DESCRIPTION
    Azure Workload Association tells Microsoft that Invoke, LLC (Microsoft partner ID 4043743) is
    your partner for the subscriptions you choose. Microsoft calls this Partner Admin Link. Microsoft
    uses it to recognize the impact Invoke has on your Azure and AI adoption, and that recognition is
    what lets Invoke keep bringing Microsoft-funded engagements and investment to your organization.

    The script runs in your tenant, under your account, and gives Invoke no access:

      1. It creates an identity named "Invoke Azure Workload Association (Partner ID 4043743)".
         The identity has no owners and no permissions in Microsoft Entra ID or Microsoft 365.
      2. It gives the identity the Contributor role on the subscriptions you choose. Microsoft only
         recognizes partners through roles that can make changes; read-only roles don't count.
      3. It associates the identity with partner ID 4043743. To do that, the identity has to sign in
         once. The script creates a temporary certificate in memory, valid for one hour, whose private
         key is never saved or shown. It signs in, makes the association, then deletes the certificate.
      4. It confirms that the identity has no passwords, certificates or federated credentials left,
         so no one can sign in as it: not Invoke, and not anyone in your organization.

    It doesn't change your users, other apps, resources, data or billing. It doesn't affect other
    partners: several partners can be associated with the same subscription.

    Subscriptions that can't take the role right now, for example one that Microsoft froze for
    inactivity, are skipped and listed with the reason. To add them or other subscriptions later, run
    the script again. Once the association is made, later runs only add the role: the identity doesn't
    sign in again, so they need Owner or User Access Administrator on those subscriptions and no
    Microsoft Entra role.

    Run it in Azure Cloud Shell (PowerShell). You need to be able to register applications (Global
    Administrator, Application Administrator or Cloud Application Administrator) and to assign roles
    on the subscriptions (Owner, User Access Administrator or Role Based Access Control Administrator).

    To end the association at any time, run Remove-AzureWorkloadAssociation.ps1 or delete the app
    registration in Microsoft Entra ID. Microsoft stops recognizing Invoke as soon as it's gone.

.PARAMETER SubscriptionId
    The subscriptions to associate. If you leave this out, the script lists your subscriptions and
    lets you choose.

.PARAMETER AllSubscriptions
    Associate every enabled subscription you can see, without asking.

.PARAMETER ManagementGroupId
    Associate a management group instead of individual subscriptions, so subscriptions you add to it
    later are included automatically.

.PARAMETER RoleName
    The role for the identity. Contributor is the standard. Read-only roles are refused because
    Microsoft doesn't recognize them, and roles that can grant access to others are refused because
    the identity never needs them.

.PARAMETER Force
    Skip the confirmation prompt.

.EXAMPLE
    ./Set-AzureWorkloadAssociation.ps1

    Lists your subscriptions, lets you choose, shows the plan and asks before changing anything.

.EXAMPLE
    ./Set-AzureWorkloadAssociation.ps1 -AllSubscriptions -WhatIf

    Shows what would happen for every subscription, without changing anything.
#>
[CmdletBinding(SupportsShouldProcess = $true, DefaultParameterSetName = 'Choose')]
param(
    [Parameter(ParameterSetName = 'Choose')]
    [string[]]$SubscriptionId,

    [Parameter(ParameterSetName = 'All', Mandatory = $true)]
    [switch]$AllSubscriptions,

    [Parameter(ParameterSetName = 'ManagementGroup', Mandatory = $true)]
    [string]$ManagementGroupId,

    [string]$RoleName = 'Contributor',
    [string]$DisplayName = 'Invoke Azure Workload Association (Partner ID 4043743)',
    [string]$OutputPath,
    [switch]$Force
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$env:SuppressAzurePowerShellBreakingChangeWarnings = 'true'

$PartnerId      = '4043743'
$PartnerName    = 'Invoke, LLC'
$InvokeTenantId = '17883ba7-2527-4dc9-8ed1-140f5bb047b9'
$AppTag         = 'InvokeAzureWorkloadAssociation'
$AssociatedTag  = "PartnerAssociated-$PartnerId"
$Everyone       = '00000000-0000-0000-0000-000000000000'
$GuidPattern    = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$ReadOnlyRoles  = @('Reader', 'Cost Management Reader', 'Billing Reader', 'Monitoring Reader', 'Log Analytics Reader', 'Security Reader', 'Backup Reader')
$GrantingRoles  = @('Owner', 'User Access Administrator', 'Role Based Access Control Administrator')

# ====================================================================== functions

# Turns what the admin typed into subscription numbers. Empty or "A" means all; "Q" means quit ($null).
function ConvertTo-AwaSelection {
    param([string]$Text, [int]$Count)
    $value = ([string]$Text).Trim()
    if ($value -eq '' -or $value -match '^(?i)a(ll)?$') { return ,@(1..$Count) }
    if ($value -match '^(?i)q(uit)?$') { return $null }
    $picked = New-Object System.Collections.Generic.List[int]
    foreach ($part in $value.Split(',')) {
        $item = $part.Trim()
        if ($item -eq '') { continue }
        if ($item -match '^(\d+)\s*-\s*(\d+)$') {
            $from = [int]$Matches[1]; $to = [int]$Matches[2]
            if ($from -gt $to) { $swap = $from; $from = $to; $to = $swap }
            for ($n = $from; $n -le $to; $n++) { $picked.Add($n) }
        } elseif ($item -match '^\d+$') {
            $picked.Add([int]$item)
        } else {
            throw "'$item' isn't a number or a range like 2-4."
        }
    }
    foreach ($n in $picked) { if ($n -lt 1 -or $n -gt $Count) { throw "There's no subscription number $n. Choose from 1 to $Count." } }
    if ($picked.Count -eq 0) { throw 'Choose at least one subscription.' }
    return ,@($picked | Sort-Object -Unique)
}

function Test-AwaRoleName {
    param([string]$Name)
    if ($ReadOnlyRoles -contains $Name -or $Name -match '(?i)reader$') {
        throw "'$Name' is read-only, and Microsoft doesn't recognize partners through read-only roles. Use Contributor."
    }
    if ($GrantingRoles -contains $Name) {
        throw "'$Name' can grant access to others, which this identity never needs. Use Contributor."
    }
}

# A property's value, or $null if the object doesn't have it (strict mode throws on missing properties).
function Get-AwaValue {
    param($Object, [string]$Name)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $null
}

# True if any permission entry allows the action and none of its notActions exclude it.
function Test-AwaPermissionAllows {
    param([object[]]$Permissions, [string]$Action)
    foreach ($permission in @($Permissions)) {
        if ($null -eq $permission) { continue }
        $allowed = @(@(Get-AwaValue $permission 'actions') | Where-Object { $_ -and $Action -like $_ }).Count -gt 0
        $denied = @(@(Get-AwaValue $permission 'notActions') | Where-Object { $_ -and $Action -like $_ }).Count -gt 0
        if ($allowed -and -not $denied) { return $true }
    }
    return $false
}

# Deny assignments override roles. Microsoft adds one when it freezes an inactive subscription, for
# example. Returns the name of the first one that blocks the action for these principals, or $null.
function Get-AwaBlockingDenyName {
    param([object[]]$DenyAssignments, [string]$Action, [string[]]$PrincipalIds = @())
    foreach ($deny in @($DenyAssignments)) {
        if ($null -eq $deny) { continue }
        $properties = Get-AwaValue $deny 'properties'
        if ($null -eq $properties) { $properties = $deny }
        $principals = @(@(Get-AwaValue $properties 'principals') | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-AwaValue $_ 'id') })
        $excluded = @(@(Get-AwaValue $properties 'excludePrincipals') | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-AwaValue $_ 'id') })
        $applies = ($principals -contains $Everyone) -or (@($principals | Where-Object { $PrincipalIds -contains $_ }).Count -gt 0)
        $isExcluded = @($excluded | Where-Object { $PrincipalIds -contains $_ }).Count -gt 0
        if ($applies -and -not $isExcluded -and (Test-AwaPermissionAllows -Permissions @(Get-AwaValue $properties 'permissions') -Action $Action)) {
            return [string](Get-AwaValue $properties 'denyAssignmentName')
        }
    }
    return $null
}

# Plain-language reason a subscription is skipped, from a deny assignment name or an Azure error.
function Get-AwaSkipReason {
    param([string]$DenyName, [string]$ErrorText)
    $text = if ($DenyName) { $DenyName } else { [string]$ErrorText }
    if ($text -match '(?i)frozen|inactivity') {
        return 'Microsoft froze this subscription for inactivity, so nothing on it can change. Ask Microsoft Support to unfreeze it if you use it, then run the script again to add it.'
    }
    if ($DenyName) { return "A deny assignment ('$DenyName') stops roles being assigned on it. Run the script again once it's lifted." }
    if ($text -match '(?i)DenyAssignmentAuthorizationFailed') { return 'A deny assignment stops roles being assigned on it. Run the script again once it''s lifted.' }
    if ($text -match '(?i)AuthorizationFailed|does not have authorization|Forbidden') {
        return 'You can''t assign roles on it. Someone with Owner or User Access Administrator on it can run the script again to add it.'
    }
    $short = ($text -replace '\s+', ' ').Trim()
    if ($short.Length -gt 300) { $short = $short.Substring(0, 300) + '...' }
    return "Azure returned: $short"
}

function ConvertTo-AwaLinkState {
    param([int]$StatusCode, [string]$Content)
    $json = $null
    if ($Content) { try { $json = $Content | ConvertFrom-Json } catch { $json = $null } }
    $properties = $null
    if ($null -ne $json -and $json.PSObject.Properties['properties']) { $properties = $json.properties }
    if ($StatusCode -eq 200 -and $null -ne $properties) {
        return [pscustomobject]@{ Status = 'Linked'; PartnerId = [string]$properties.partnerId; PartnerName = [string]$properties.partnerName; State = [string]$properties.state; Detail = $null }
    }
    $detail = [string]$Content
    if ($StatusCode -eq 404 -or $detail -match '(?i)not\s*found|does not exist|no partner') {
        return [pscustomobject]@{ Status = 'NotLinked'; PartnerId = $null; PartnerName = $null; State = $null; Detail = $detail }
    }
    return [pscustomobject]@{ Status = 'Error'; PartnerId = $null; PartnerName = $null; State = $null; Detail = "HTTP $($StatusCode): $detail" }
}

# Never replaces an active association with another partner.
function Get-AwaLinkDecision {
    param($LinkState, [string]$ExpectedPartnerId = $PartnerId)
    switch ([string]$LinkState.Status) {
        'NotLinked' { return 'Associate' }
        'Linked' {
            if ([string]$LinkState.State -ne 'Active') { return 'Associate' }
            if ([string]$LinkState.PartnerId -eq $ExpectedPartnerId) { return 'AlreadyAssociated' }
            return 'OtherPartner'
        }
        default { return 'Error' }
    }
}

function ConvertTo-AwaBase64Url {
    param([byte[]]$Bytes)
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

# A short-lived certificate that exists only in this session. Only its public part is uploaded.
# Certificates store whole seconds, and Microsoft Entra ID rejects a credential whose dates fall
# outside its certificate's, so the times are whole seconds and the credential sits a minute inside.
function New-AwaTemporaryCertificate {
    param([int]$Minutes = 60)
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    $request = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest(
        'CN=Invoke Azure Workload Association (temporary)', $rsa,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256,
        [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $now = [DateTimeOffset]::FromUnixTimeSeconds([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
    $notBefore = $now.AddMinutes(-5)
    $notAfter = $now.AddMinutes($Minutes)
    $certificate = $request.CreateSelfSigned($notBefore, $notAfter)
    return [pscustomobject]@{
        Certificate     = $certificate
        Rsa             = $rsa
        NotBefore       = $notBefore
        NotAfter        = $notAfter
        CredentialStart = $notBefore.AddMinutes(1).UtcDateTime
        CredentialEnd   = $notAfter.AddMinutes(-1).UtcDateTime
    }
}

# Signed client assertion (RFC 7523) for the Microsoft identity platform. Microsoft asks for PS256
# with a SHA-256 thumbprint; RS256 with a SHA-1 thumbprint is the older form, kept as a fallback.
function New-AwaClientAssertion {
    param([string]$TenantId, [string]$ClientId, $Certificate, $Rsa, [DateTimeOffset]$Now = [DateTimeOffset]::UtcNow,
        [ValidateSet('PS256', 'RS256')][string]$Algorithm = 'PS256')
    if ($Algorithm -eq 'PS256') {
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try { $thumb256 = $sha256.ComputeHash($Certificate.RawData) } finally { $sha256.Dispose() }
        $header = [ordered]@{ alg = 'PS256'; typ = 'JWT'; 'x5t#S256' = (ConvertTo-AwaBase64Url $thumb256) }
        $padding = [System.Security.Cryptography.RSASignaturePadding]::Pss
    } else {
        $header = [ordered]@{ alg = 'RS256'; typ = 'JWT'; x5t = (ConvertTo-AwaBase64Url $Certificate.GetCertHash()) }
        $padding = [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
    }
    $unix = $Now.ToUnixTimeSeconds()
    $payload = [ordered]@{
        aud = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/token"
        iss = $ClientId
        sub = $ClientId
        jti = [guid]::NewGuid().ToString()
        nbf = $unix - 60
        iat = $unix
        exp = $unix + 540
    }
    $encode = { param($object) ConvertTo-AwaBase64Url ([Text.Encoding]::UTF8.GetBytes(($object | ConvertTo-Json -Compress))) }
    $unsigned = (& $encode $header) + '.' + (& $encode $payload)
    $signature = $Rsa.SignData([Text.Encoding]::UTF8.GetBytes($unsigned), [System.Security.Cryptography.HashAlgorithmName]::SHA256, $padding)
    return $unsigned + '.' + (ConvertTo-AwaBase64Url $signature)
}

function Get-AwaErrorText {
    param($ErrorRecord)
    if ($ErrorRecord.ErrorDetails -and $ErrorRecord.ErrorDetails.Message) {
        try {
            $body = $ErrorRecord.ErrorDetails.Message | ConvertFrom-Json
            if ($body.PSObject.Properties['error_description']) { return [string]$body.error_description }
        } catch { }
        return [string]$ErrorRecord.ErrorDetails.Message
    }
    return [string]$ErrorRecord.Exception.Message
}

# Signs in as the identity with the temporary certificate. New credentials can take a minute or two
# to reach every Microsoft Entra ID server, so it retries for up to three minutes, alternating the
# current and older assertion formats.
function Get-AwaIdentityToken {
    param([string]$TenantId, [string]$ClientId, $TemporaryCertificate)
    $deadline = (Get-Date).AddMinutes(3)
    $lastError = ''
    $attempt = 0
    while ((Get-Date) -lt $deadline) {
        $algorithm = @('PS256', 'RS256')[$attempt % 2]
        $attempt++
        $body = @{
            client_id             = $ClientId
            scope                 = 'https://management.azure.com/.default'
            grant_type            = 'client_credentials'
            client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
            client_assertion      = (New-AwaClientAssertion -TenantId $TenantId -ClientId $ClientId -Certificate $TemporaryCertificate.Certificate -Rsa $TemporaryCertificate.Rsa -Algorithm $algorithm)
        }
        try {
            $response = Invoke-RestMethod -Method POST -Uri "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/token" -Body $body -ContentType 'application/x-www-form-urlencoded'
            return [string]$response.access_token
        } catch {
            $lastError = Get-AwaErrorText $_
            if ($lastError -match 'AADSTS53003|AADSTS7000112|AADSTS700024') { break }
            if ($attempt % 2 -eq 1) { continue }
            Write-Host '    Waiting for Microsoft Entra ID to recognize the temporary certificate...'
            Start-Sleep -Seconds 10
        }
    }
    throw "The identity couldn't sign in with its temporary certificate. $lastError"
}

function Invoke-AwaArm {
    param([string]$Method, [string]$Path, [string]$Token)
    try {
        $response = Invoke-WebRequest -Method $Method -Uri ('https://management.azure.com' + $Path) -Headers @{ Authorization = "Bearer $Token" } -ContentType 'application/json' -UseBasicParsing
        return [pscustomobject]@{ StatusCode = [int]$response.StatusCode; Content = [string]$response.Content }
    } catch {
        $status = 0
        if ($_.Exception.PSObject.Properties['Response'] -and $null -ne $_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
        $content = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { [string]$_.ErrorDetails.Message } else { [string]$_.Exception.Message }
        return [pscustomobject]@{ StatusCode = $status; Content = $content }
    }
}

function Invoke-AwaRetry {
    param([scriptblock]$Action, [string]$RetryPattern, [int]$Attempts = 8, [int]$DelaySeconds = 10)
    for ($i = 1; $i -le $Attempts; $i++) {
        try { return (& $Action) }
        catch {
            if ($i -eq $Attempts -or $_.Exception.Message -notmatch $RetryPattern) { throw }
            Write-Host "    Waiting for Microsoft Entra ID to catch up ($i of $Attempts)..."
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

function Search-AwaGraph {
    param([string]$Query)
    if (-not (Get-Command Search-AzGraph -ErrorAction SilentlyContinue)) { return @() }
    try {
        $result = Search-AzGraph -Query $Query -UseTenantScope -First 1000 -ErrorAction Stop
        if ($null -ne $result -and $result.PSObject.Properties['Data']) { return @($result.Data) }
        return @($result)
    } catch { return @() }
}

# Labels subscriptions with workloads Invoke commonly helps with, to make choosing easier.
function Get-AwaWorkloadHints {
    $hints = @{}
    $query = "resources | where type in~ ('microsoft.powerplatform/accounts','microsoft.operationsmanagement/solutions','microsoft.cognitiveservices/accounts','microsoft.machinelearningservices/workspaces','microsoft.desktopvirtualization/hostpools') | extend workload = case(type =~ 'microsoft.powerplatform/accounts', 'Copilot billing', type =~ 'microsoft.operationsmanagement/solutions' and name startswith 'SecurityInsights', 'Microsoft Sentinel', type in~ ('microsoft.cognitiveservices/accounts','microsoft.machinelearningservices/workspaces'), 'Azure AI', type =~ 'microsoft.desktopvirtualization/hostpools', 'Azure Virtual Desktop', '') | where workload != '' | summarize workloads = make_set(workload) by subscriptionId"
    foreach ($row in Search-AwaGraph $query) { $hints[([string]$row.subscriptionId).ToLowerInvariant()] = @($row.workloads) }
    $defender = "securityresources | where type =~ 'microsoft.security/pricings' | where tostring(properties.pricingTier) =~ 'Standard' | distinct subscriptionId"
    foreach ($row in Search-AwaGraph $defender) {
        $id = ([string]$row.subscriptionId).ToLowerInvariant()
        if (-not $hints.ContainsKey($id)) { $hints[$id] = @() }
        $hints[$id] = @($hints[$id]) + 'Defender for Cloud'
    }
    return $hints
}

function Get-AwaAssignedScopes {
    param([string]$PrincipalId)
    $scopes = @{}
    if (-not $PrincipalId) { return $scopes }
    $query = "authorizationresources | where type =~ 'microsoft.authorization/roleassignments' | where tostring(properties.principalId) =~ '$PrincipalId' | project scope = tolower(tostring(properties.scope))"
    foreach ($row in Search-AwaGraph $query) { $scopes[[string]$row.scope] = $true }
    return $scopes
}

function Test-AwaCanAssignRoles {
    param([string]$Scope)
    $response = Invoke-AzRestMethod -Method GET -Path "$($Scope)/providers/Microsoft.Authorization/permissions?api-version=2022-04-01"
    if ($response.StatusCode -ne 200) { return $null }
    $permissions = @(($response.Content | ConvertFrom-Json).value)
    return (Test-AwaPermissionAllows -Permissions $permissions -Action 'Microsoft.Authorization/roleAssignments/write')
}

# The permissions check above doesn't account for deny assignments, so they're checked separately.
function Get-AwaRoleDenyName {
    param([string]$Scope, [string[]]$PrincipalIds = @())
    $response = Invoke-AzRestMethod -Method GET -Path "$($Scope)/providers/Microsoft.Authorization/denyAssignments?api-version=2022-04-01&`$filter=atScope()"
    if ($response.StatusCode -ne 200) { return $null }
    $denies = @(($response.Content | ConvertFrom-Json).value)
    return (Get-AwaBlockingDenyName -DenyAssignments $denies -Action 'Microsoft.Authorization/roleAssignments/write' -PrincipalIds $PrincipalIds)
}

function Remove-AwaOwners {
    param([ValidateSet('applications', 'servicePrincipals')][string]$Collection, [string]$ObjectId)
    $removed = 0
    $response = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/$Collection/$ObjectId/owners?`$select=id"
    if ($response.StatusCode -ne 200) { throw "Couldn't read the owners of the $Collection object (HTTP $($response.StatusCode))." }
    foreach ($owner in @(($response.Content | ConvertFrom-Json).value)) {
        $delete = Invoke-AzRestMethod -Method DELETE -Uri "https://graph.microsoft.com/v1.0/$Collection/$ObjectId/owners/$($owner.id)/`$ref"
        if ($delete.StatusCode -ge 300) { throw "Couldn't remove an owner from the $Collection object (HTTP $($delete.StatusCode))." }
        $removed++
    }
    return $removed
}

function Get-AwaCredentialCount {
    param($Application, $ServicePrincipal)
    $count = 0
    $count += @(Get-AzADAppCredential -ObjectId $Application.Id -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ }).Count
    $count += @(Get-AzADSpCredential -ObjectId $ServicePrincipal.Id -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ }).Count
    $count += @(Get-AzADAppFederatedCredential -ApplicationObjectId $Application.Id -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ }).Count
    return $count
}

function Remove-AwaCredentials {
    param($Application, $ServicePrincipal)
    foreach ($c in @(Get-AzADAppCredential -ObjectId $Application.Id -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ })) {
        Remove-AzADAppCredential -ObjectId $Application.Id -KeyId $c.KeyId -ErrorAction Stop
    }
    foreach ($c in @(Get-AzADSpCredential -ObjectId $ServicePrincipal.Id -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ })) {
        Remove-AzADSpCredential -ObjectId $ServicePrincipal.Id -KeyId $c.KeyId -ErrorAction Stop
    }
    foreach ($c in @(Get-AzADAppFederatedCredential -ApplicationObjectId $Application.Id -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ })) {
        Remove-AzADAppFederatedCredential -ApplicationObjectId $Application.Id -FederatedCredentialId $c.Id -ErrorAction Stop
    }
}

# Records the association on the app registration, so later runs only add the role and the identity
# never needs to sign in again.
function Set-AwaAssociatedTag {
    param($Application)
    $tags = @(@($Application.Tag) | Where-Object { $_ })
    if ($tags -contains $AssociatedTag) { return }
    $body = @{ tags = @($tags + $AssociatedTag) } | ConvertTo-Json -Compress
    $response = Invoke-AzRestMethod -Method PATCH -Uri "https://graph.microsoft.com/v1.0/applications/$($Application.Id)" -Payload $body
    if ($response.StatusCode -ge 300) { Write-Warning "Couldn't record the association on the app registration (HTTP $($response.StatusCode)). The next run will confirm it again." }
}

function Write-AwaStep([string]$Text) { Write-Host ''; Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-AwaDone([string]$Text) { Write-Host "    $Text" -ForegroundColor Green }

# Tests load the functions above without running anything below.
if ($MyInvocation.InvocationName -eq '.') { return }

# ====================================================================== checks (nothing changes here)

Write-Host ''
Write-Host 'Azure Workload Association with Invoke' -ForegroundColor Cyan
Write-Host 'Tells Microsoft that Invoke is your partner for the subscriptions you choose, so Microsoft'
Write-Host 'recognizes Invoke''s impact and Invoke can bring Microsoft investment to your projects.'
Write-Host 'Invoke gets no access, and no one can sign in as the identity this creates.'

foreach ($module in 'Az.Accounts', 'Az.Resources') {
    if (-not (Get-Module -ListAvailable -Name $module)) {
        throw "The $module module is missing. Run this in Azure Cloud Shell, or install it with: Install-Module Az -Scope CurrentUser"
    }
}
$context = Get-AzContext
if ($null -eq $context -or $null -eq $context.Account) {
    throw 'You are not signed in to Azure. Cloud Shell signs you in automatically; elsewhere run Connect-AzAccount -TenantId <your tenant ID>.'
}
$tenantId = [string]$context.Tenant.Id
# Cloud Shell signs in through a managed identity proxy ("MSI@..."), so ask Microsoft Graph who is signed in.
$signedInAs = [string]$context.Account.Id
$me = $null
try {
    $me = Get-AzADUser -SignedIn -ErrorAction Stop
    if ($null -ne $me -and $me.UserPrincipalName) { $signedInAs = [string]$me.UserPrincipalName }
} catch { }
$callerIds = @()
if ($null -ne $me -and $me.Id) { $callerIds += [string]$me.Id }
$testOnly = ($tenantId -eq $InvokeTenantId)

Test-AwaRoleName $RoleName

$app = @(Get-AzADApplication -DisplayName $DisplayName -ErrorAction SilentlyContinue | Where-Object { $null -ne $_ }) | Select-Object -First 1
if ($null -ne $app -and @($app.Tag) -notcontains $AppTag) {
    throw "An app named '$DisplayName' already exists but wasn't created by this script. Run again with -DisplayName '<another name>'."
}
$alreadyAssociated = ($null -ne $app -and @($app.Tag) -contains $AssociatedTag)
$sp = $null
if ($null -ne $app) { $sp = Get-AzADServicePrincipal -ApplicationId $app.AppId -ErrorAction SilentlyContinue }
# The association belongs to the service principal, so a new one has to be associated again.
if ($null -eq $sp) { $alreadyAssociated = $false }
$existingScopes = @{}
if ($null -ne $sp) { $existingScopes = Get-AwaAssignedScopes -PrincipalId $sp.Id }

# ---------------------------------------------------------------------- what to associate
$targets = @()
if ($PSCmdlet.ParameterSetName -eq 'ManagementGroup') {
    $scope = "/providers/Microsoft.Management/managementGroups/$ManagementGroupId"
    $found = Invoke-AzRestMethod -Method GET -Path "$($scope)?api-version=2021-04-01"
    if ($found.StatusCode -ne 200) { throw "Couldn't find management group '$ManagementGroupId' (HTTP $($found.StatusCode))." }
    $name = [string](($found.Content | ConvertFrom-Json).properties.displayName)
    $targets += [pscustomobject]@{ Scope = $scope; Name = "$name (management group, includes future subscriptions)" }
} else {
    $subscriptions = @(Get-AzSubscription -TenantId $tenantId -WarningAction SilentlyContinue -ErrorAction Stop | Where-Object { $_.State -eq 'Enabled' } | Sort-Object Name)
    if ($subscriptions.Count -eq 0) { throw "You can't see any enabled subscriptions in tenant $tenantId. Ask an admin with access to run this script." }

    if ($PSCmdlet.ParameterSetName -eq 'All') {
        $chosen = $subscriptions
    } elseif ($SubscriptionId) {
        $chosen = @()
        foreach ($id in $SubscriptionId) {
            $match = @($subscriptions | Where-Object { $_.Id -eq $id.Trim() })
            if ($match.Count -eq 0) { throw "Subscription $id isn't one of the enabled subscriptions you can see in this tenant." }
            $chosen += $match[0]
        }
    } else {
        $hints = Get-AwaWorkloadHints
        Write-Host ''
        Write-Host 'Your subscriptions. Workloads Invoke often helps with are listed to help you choose.' -ForegroundColor Cyan
        Write-Host ''
        for ($i = 0; $i -lt $subscriptions.Count; $i++) {
            $s = $subscriptions[$i]
            $key = ([string]$s.Id).ToLowerInvariant()
            $notes = @()
            if ($hints.ContainsKey($key)) { $notes += @($hints[$key] | Sort-Object -Unique) }
            if ($existingScopes.ContainsKey("/subscriptions/$key")) { $notes += 'already associated' }
            $label = if ($notes.Count -gt 0) { '  [' + ($notes -join ', ') + ']' } else { '' }
            Write-Host ("  {0,3}. {1}  {2}{3}" -f ($i + 1), $s.Name, $s.Id, $label)
        }
        Write-Host ''
        Write-Host 'Choose the subscriptions Invoke helps you with. For security work that is usually all of them.'
        $answer = Read-Host "Press Enter for all $($subscriptions.Count), type numbers such as 1,3,5-7, or Q to quit"
        $selection = ConvertTo-AwaSelection -Text $answer -Count $subscriptions.Count
        if ($null -eq $selection) { Write-Host 'Nothing was changed.'; return }
        $chosen = @($selection | ForEach-Object { $subscriptions[$_ - 1] })
    }
    foreach ($s in $chosen) { $targets += [pscustomobject]@{ Scope = "/subscriptions/$($s.Id)"; Name = [string]$s.Name } }
}

# ---------------------------------------------------------------------- which ones can take the role now?
# Anything that can't (a frozen subscription, say) is skipped with the reason, and the rest go ahead.
$skipped = @()
$ready = @()
foreach ($target in $targets) {
    if ($existingScopes.ContainsKey($target.Scope.ToLowerInvariant())) { $ready += $target; continue }
    $denyName = Get-AwaRoleDenyName -Scope $target.Scope -PrincipalIds $callerIds
    if ($denyName) {
        $skipped += [pscustomobject]@{ Scope = $target.Scope; Name = $target.Name; Reason = (Get-AwaSkipReason -DenyName $denyName) }
        continue
    }
    $can = Test-AwaCanAssignRoles -Scope $target.Scope
    if ($can -eq $false) {
        $skipped += [pscustomobject]@{ Scope = $target.Scope; Name = $target.Name; Reason = (Get-AwaSkipReason -ErrorText 'AuthorizationFailed') }
        continue
    }
    if ($null -eq $can) { Write-Warning "Couldn't confirm that you can assign roles on $($target.Name). The role step will tell you if you can't." }
    $ready += $target
}
if ($ready.Count -eq 0) {
    $list = ($skipped | ForEach-Object { "  - $($_.Name): $($_.Reason)" }) -join "`n"
    throw "None of the chosen subscriptions can take the role right now, so nothing has been changed:`n$list"
}
$targets = $ready
$roleDefinition = Get-AzRoleDefinition -Name $RoleName -Scope $targets[0].Scope -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
if ($null -eq $roleDefinition) { throw "There's no Azure role named '$RoleName'." }

# ---------------------------------------------------------------------- the plan
Write-Host ''
Write-Host 'Here is what will happen' -ForegroundColor Cyan
Write-Host "  Tenant             $tenantId"
Write-Host "  Set up by          $signedInAs"
Write-Host "  Identity           $DisplayName"
Write-Host "  Role               $RoleName, on $($targets.Count) $(if ($targets.Count -eq 1) { 'scope' } else { 'scopes' }):"
foreach ($target in $targets) { Write-Host "                       $($target.Name)" }
if ($skipped.Count -gt 0) {
    Write-Host "  Skipped            $($skipped.Count) that can't take the role right now:" -ForegroundColor Yellow
    foreach ($s in $skipped) { Write-Host "                       $($s.Name): $($s.Reason)" -ForegroundColor Yellow }
}
Write-Host "  Associated with    $PartnerName, Microsoft partner ID $PartnerId"
if ($alreadyAssociated) {
    Write-Host '  Sign-in this run   none: the association was made on an earlier run'
} else {
    Write-Host '  Sign-in this run   once, as the identity, with a temporary certificate that is then deleted'
}
Write-Host '  Invoke''s access    none'
Write-Host '  Sign-in afterwards none: no passwords, certificates or federated credentials, and no owners'
if ($testOnly) { Write-Host "  Note               This is Invoke's own tenant, so the association itself is skipped (test run)." -ForegroundColor Yellow }

if ($WhatIfPreference) { Write-Host ''; Write-Host 'WhatIf: nothing was changed.'; return }
if (-not $Force -and -not $PSCmdlet.ShouldContinue('Go ahead?', 'Azure Workload Association with Invoke')) {
    Write-Host 'Nothing was changed.'
    return
}

# ====================================================================== changes

Write-AwaStep 'Identity'
$note = "Azure Workload Association with Invoke, LLC (Microsoft partner ID $PartnerId); Microsoft calls this Partner Admin Link. It tells Microsoft that Invoke is your partner for these subscriptions, so Invoke can bring Microsoft investment to your projects. It has no passwords, certificates, federated credentials or owners, so no one can sign in as it. Delete this app registration to end the association."
if ($null -eq $app) {
    try {
        $app = New-AzADApplication -DisplayName $DisplayName -SignInAudience AzureADMyOrg -Note $note -Tag @($AppTag, "PartnerId-$PartnerId") -ErrorAction Stop
    } catch {
        if ($_.Exception.Message -match '(?i)Insufficient privileges|Authorization_RequestDenied|Forbidden') {
            throw "You don't have permission to register applications. Ask a Global Administrator, Application Administrator or Cloud Application Administrator to run this script. Nothing has been changed."
        }
        throw
    }
    if ($null -eq $app -or -not $app.AppId) { throw "Creating the identity didn't return an app. Nothing else has been changed." }
    Write-AwaDone "Created the app registration (client ID $($app.AppId))."
} else {
    Write-AwaDone "Found the existing app registration (client ID $($app.AppId))."
}
if ($null -eq $sp) {
    $appId = $app.AppId
    $sp = Invoke-AwaRetry -RetryPattern '(?i)not\s*found|does not exist|NoSuchApplication' -Action { New-AzADServicePrincipal -ApplicationId $appId -Tag @($AppTag) -ErrorAction Stop }
    if ($null -eq $sp -or -not $sp.Id) { throw "Creating the service principal didn't return one. Run the script again." }
    Write-AwaDone "Created the service principal (object ID $($sp.Id))."
} else {
    Write-AwaDone "Found the existing service principal (object ID $($sp.Id))."
}
$ownersRemoved = (Remove-AwaOwners -Collection applications -ObjectId $app.Id) + (Remove-AwaOwners -Collection servicePrincipals -ObjectId $sp.Id)
Write-AwaDone $(if ($ownersRemoved -gt 0) { "Removed $ownersRemoved owner(s). It has no owners." } else { 'It has no owners.' })
Remove-AwaCredentials -Application $app -ServicePrincipal $sp

Write-AwaStep "Role: $RoleName"
$spId = $sp.Id
$inPlace = @()
foreach ($target in $targets) {
    if ($existingScopes.ContainsKey($target.Scope.ToLowerInvariant())) {
        $current = @(Get-AzRoleAssignment -ObjectId $spId -Scope $target.Scope -ErrorAction SilentlyContinue -WarningAction SilentlyContinue | Where-Object { $_.Scope -eq $target.Scope -and $_.RoleDefinitionName -eq $RoleName })
        if ($current.Count -gt 0) { Write-AwaDone "Already in place on $($target.Name)"; $inPlace += $target; continue }
    }
    $scope = $target.Scope
    try {
        Invoke-AwaRetry -RetryPattern '(?i)PrincipalNotFound|does not exist in the directory|not found' -Action {
            New-AzRoleAssignment -ObjectId $spId -ObjectType ServicePrincipal -RoleDefinitionName $RoleName -Scope $scope -WarningAction SilentlyContinue -ErrorAction Stop | Out-Null
        } | Out-Null
        Write-AwaDone "Assigned on $($target.Name)"
        $inPlace += $target
    } catch {
        $message = [string]$_.Exception.Message
        if ($message -match '(?i)RoleAssignmentExists|already exists') { Write-AwaDone "Already in place on $($target.Name)"; $inPlace += $target; continue }
        $reason = Get-AwaSkipReason -ErrorText $message
        Write-Host "    Skipped $($target.Name): $reason" -ForegroundColor Yellow
        $skipped += [pscustomobject]@{ Scope = $target.Scope; Name = $target.Name; Reason = $reason }
    }
}
if ($inPlace.Count -eq 0 -and $existingScopes.Count -eq 0) {
    throw "The role couldn't be assigned anywhere, so the identity hasn't been associated. It has no roles and no credentials. Run the script again once the issue above is fixed, or remove the identity with Remove-AzureWorkloadAssociation.ps1."
}

Write-AwaStep "Association with partner ID $PartnerId"
$status = 'Unknown'
if ($alreadyAssociated) {
    $status = 'Already associated'
    Write-AwaDone 'Associated on an earlier run, so the identity didn''t sign in. New subscriptions only need the role.'
} else {
    $temporary = New-AwaTemporaryCertificate -Minutes 60
    try {
        $certificateValue = [Convert]::ToBase64String($temporary.Certificate.RawData)
        try {
            New-AzADAppCredential -ObjectId $app.Id -CertValue $certificateValue -StartDate $temporary.CredentialStart -EndDate $temporary.CredentialEnd -ErrorAction Stop | Out-Null
        } catch {
            $detail = [string]$_.Exception.Message
            if ($detail -match '(?i)Insufficient privileges|Authorization_RequestDenied|Forbidden') {
                throw "You don't have permission to add the temporary certificate. The role is in place; to finish the association, a Global Administrator, Application Administrator or Cloud Application Administrator runs the script again."
            }
            if ($detail -match '(?i)polic') {
                throw "Your tenant's app management policy doesn't allow the temporary certificate. Invoke can complete the association with you in the Azure portal instead. Details: $detail"
            }
            throw "Couldn't add the temporary certificate. Details: $detail"
        }
        Write-AwaDone 'Added a temporary certificate (in memory only, expires within an hour).'
        $token = Get-AwaIdentityToken -TenantId $tenantId -ClientId $app.AppId -TemporaryCertificate $temporary
        $read = Invoke-AwaArm -Method GET -Path '/providers/Microsoft.ManagementPartner/partners?api-version=2018-02-01' -Token $token
        $state = ConvertTo-AwaLinkState -StatusCode $read.StatusCode -Content $read.Content
        switch (Get-AwaLinkDecision -LinkState $state) {
            'AlreadyAssociated' { $status = 'Already associated'; Write-AwaDone "Already associated with $PartnerId." }
            'OtherPartner' { throw "This identity is associated with partner $($state.PartnerId) ($($state.PartnerName)). The script never replaces another partner's association. Contact Invoke." }
            'Error' { throw "Couldn't read the identity's association. $($state.Detail)" }
            'Associate' {
                if ($testOnly) {
                    $status = 'Test run (not associated)'
                    Write-AwaDone "Signed in as the identity and confirmed it could be associated. Skipped in Invoke's own tenant."
                } else {
                    $put = Invoke-AwaArm -Method PUT -Path "/providers/Microsoft.ManagementPartner/partners/$($PartnerId)?api-version=2018-02-01" -Token $token
                    if ($put.StatusCode -ne 200) { throw "The association failed (HTTP $($put.StatusCode)). $($put.Content)" }
                    $check = Invoke-AwaArm -Method GET -Path '/providers/Microsoft.ManagementPartner/partners?api-version=2018-02-01' -Token $token
                    $after = ConvertTo-AwaLinkState -StatusCode $check.StatusCode -Content $check.Content
                    if ((Get-AwaLinkDecision -LinkState $after) -ne 'AlreadyAssociated') { throw "The association call succeeded, but the check afterwards shows: $($after.Status) $($after.Detail)" }
                    $status = 'Associated'
                    Write-AwaDone "Associated with $PartnerName ($PartnerId)."
                }
            }
        }
    } finally {
        $token = $null
        Remove-AwaCredentials -Application $app -ServicePrincipal $sp
        $temporary.Rsa.Dispose()
        Write-AwaDone 'Deleted the temporary certificate.'
    }
    if ($status -eq 'Associated' -or $status -eq 'Already associated') { Set-AwaAssociatedTag -Application $app }
}

Write-AwaStep 'Final check'
$credentialCount = Get-AwaCredentialCount -Application $app -ServicePrincipal $sp
if ($credentialCount -gt 0) { throw "The identity still has $credentialCount credential(s). Remove them under Certificates & secrets in Microsoft Entra ID." }
Write-AwaDone 'No passwords, certificates or federated credentials: no one can sign in as this identity.'
$ownerCheck = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/applications/$($app.Id)/owners?`$select=id"
$ownerCount = @(($ownerCheck.Content | ConvertFrom-Json).value).Count
if ($ownerCount -gt 0) { throw "The app registration still has $ownerCount owner(s). Remove them in Microsoft Entra ID." }
Write-AwaDone 'No owners.'

# ====================================================================== summary
$earlier = @($existingScopes.Keys | Where-Object { $key = $_; @($inPlace | Where-Object { $_.Scope.ToLowerInvariant() -eq $key }).Count -eq 0 } | Sort-Object)
$summary = [ordered]@{
    association              = "Azure Workload Association with $PartnerName (Microsoft partner ID $PartnerId)"
    status                   = $status
    tenantId                 = $tenantId
    identity                 = $DisplayName
    clientId                 = $app.AppId
    servicePrincipalObjectId = $sp.Id
    role                     = $RoleName
    scopes                   = @($inPlace | ForEach-Object { [ordered]@{ name = $_.Name; scope = $_.Scope } })
    skipped                  = @($skipped | ForEach-Object { [ordered]@{ name = $_.Name; scope = $_.Scope; reason = $_.Reason } })
    alsoInPlaceFromEarlier   = $earlier
    credentials              = 'none'
    owners                   = 'none'
    setUpBy                  = $signedInAs
    setUpOnUtc               = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}
if (-not $OutputPath) { $OutputPath = Join-Path $HOME 'azure-workload-association-invoke.json' }
$json = $summary | ConvertTo-Json -Depth 5
Set-Content -LiteralPath $OutputPath -Value $json -Encoding UTF8

Write-Host ''
Write-Host "Done. $status." -ForegroundColor Green
if ($skipped.Count -gt 0) {
    Write-Host "Skipped $($skipped.Count) that couldn't take the role:" -ForegroundColor Yellow
    foreach ($s in $skipped) { Write-Host "  - $($s.Name): $($s.Reason)" -ForegroundColor Yellow }
}
Write-Host 'Microsoft''s partner reporting reflects new associations within about a month.'
Write-Host 'Please send this summary to your Invoke contact. None of it is secret:'
Write-Host $json
Write-Host ''
Write-Host "Saved to $OutputPath"
Write-Host 'To add subscriptions later, run this script again: once associated, it only needs Owner or User'
Write-Host 'Access Administrator on them. To end the association, run Remove-AzureWorkloadAssociation.ps1'
Write-Host 'or delete the app registration in Microsoft Entra ID.'
