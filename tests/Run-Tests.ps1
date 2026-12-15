<#
.SYNOPSIS
    Checks the Azure Workload Association kit without touching Azure.

.DESCRIPTION
    Every script must parse and be plain ASCII (Windows PowerShell reads BOM-less files as ANSI).
    The setup script's logic is loaded by dot-sourcing it, which defines its functions without
    running anything. Runs in Windows PowerShell 5.1 and PowerShell 7. Exits 1 if anything fails.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$root = Split-Path -Path $PSScriptRoot -Parent
$script:Failures = New-Object System.Collections.Generic.List[string]
$script:Passed = 0

function Assert-Equal($Expected, $Actual, [string]$Name) {
    if ($Expected -eq $Actual) { $script:Passed++ } else { $script:Failures.Add("$Name - expected '$Expected', got '$Actual'") }
}
function Assert-True($Condition, [string]$Name) {
    if ($Condition) { $script:Passed++ } else { $script:Failures.Add("$Name - expected true") }
}
function Assert-Throws([scriptblock]$Action, [string]$Name) {
    $threw = $false
    try { & $Action | Out-Null } catch { $threw = $true }
    Assert-True $threw "$Name (throws)"
}

# ---------------------------------------------------------------- 1. every script parses and is ASCII
foreach ($file in Get-ChildItem -Path $root -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1' }) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors) | Out-Null
    $detail = ''
    if ($errors.Count -gt 0) { $detail = ' - ' + (($errors | ForEach-Object { "$($_.Message) (line $($_.Extent.StartLineNumber))" }) -join '; ') }
    Assert-True ($errors.Count -eq 0) "Parses: $($file.Name)$detail"
    $nonAscii = 0
    foreach ($b in [System.IO.File]::ReadAllBytes($file.FullName)) { if ($b -gt 127) { $nonAscii++ } }
    Assert-True ($nonAscii -eq 0) "Plain ASCII: $($file.Name)"
}

# ---------------------------------------------------------------- 2. load the setup script's functions
$setup = Join-Path (Join-Path $root 'scripts') 'Set-AzureWorkloadAssociation.ps1'
. $setup
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Assert-Equal '4043743' $PartnerId 'Partner ID'
Assert-Equal '17883ba7-2527-4dc9-8ed1-140f5bb047b9' $InvokeTenantId "Invoke's tenant (never associated)"
Assert-Equal 'Invoke Azure Workload Association (Partner ID 4043743)' $DisplayName 'Identity name'
Assert-Equal 'Contributor' $RoleName 'Default role'

# ---------------------------------------------------------------- 3. choosing subscriptions
Assert-Equal '1,2,3,4,5' ((ConvertTo-AwaSelection -Text '' -Count 5) -join ',') 'Enter means all'
Assert-Equal '1,2,3' ((ConvertTo-AwaSelection -Text 'A' -Count 3) -join ',') 'A means all'
Assert-Equal '1' ((ConvertTo-AwaSelection -Text '' -Count 1) -join ',') 'One subscription'
Assert-True ($null -eq (ConvertTo-AwaSelection -Text 'q' -Count 5)) 'Q quits'
Assert-Equal '1,3,5,6,7' ((ConvertTo-AwaSelection -Text '1, 3,5-7' -Count 9) -join ',') 'Numbers and a range'
Assert-Equal '5,6,7' ((ConvertTo-AwaSelection -Text '7-5' -Count 9) -join ',') 'Reversed range'
Assert-Equal '1,2' ((ConvertTo-AwaSelection -Text '2,1,1' -Count 3) -join ',') 'Duplicates removed and sorted'
Assert-Throws { ConvertTo-AwaSelection -Text '0' -Count 5 } 'Zero is out of range'
Assert-Throws { ConvertTo-AwaSelection -Text '6' -Count 5 } 'Number above the list'
Assert-Throws { ConvertTo-AwaSelection -Text 'prod' -Count 5 } 'Text that is not a number'
Assert-Throws { ConvertTo-AwaSelection -Text ',' -Count 5 } 'Nothing chosen'

# ---------------------------------------------------------------- 4. roles
Assert-Throws { Test-AwaRoleName 'Reader' } 'Reader is refused'
Assert-Throws { Test-AwaRoleName 'Cost Management Reader' } 'Cost Management Reader is refused'
Assert-Throws { Test-AwaRoleName 'Security Reader' } 'Security Reader is refused'
Assert-Throws { Test-AwaRoleName 'Owner' } 'Owner is refused'
Assert-Throws { Test-AwaRoleName 'User Access Administrator' } 'User Access Administrator is refused'
Assert-Throws { Test-AwaRoleName 'Role Based Access Control Administrator' } 'RBAC Administrator is refused'
$ok = $true
try { Test-AwaRoleName 'Contributor'; Test-AwaRoleName 'Security Admin' } catch { $ok = $false }
Assert-True $ok 'Contributor and Security Admin are allowed'

# ---------------------------------------------------------------- 5. can the admin assign roles?
function New-TestPermission([string[]]$Actions, [string[]]$NotActions = @()) {
    [pscustomobject]@{ actions = $Actions; notActions = $NotActions }
}
$write = 'Microsoft.Authorization/roleAssignments/write'
Assert-True (Test-AwaPermissionAllows -Permissions @(New-TestPermission @('*')) -Action $write) 'Owner can assign roles'
Assert-True (Test-AwaPermissionAllows -Permissions @(New-TestPermission @('*/read', 'Microsoft.Authorization/*', 'Microsoft.Support/*')) -Action $write) 'User Access Administrator can assign roles'
Assert-True (Test-AwaPermissionAllows -Permissions @(New-TestPermission @('Microsoft.Authorization/roleAssignments/write', 'Microsoft.Authorization/roleAssignments/delete')) -Action $write) 'RBAC Administrator can assign roles'
Assert-True (-not (Test-AwaPermissionAllows -Permissions @(New-TestPermission @('*') @('Microsoft.Authorization/*/Delete', 'Microsoft.Authorization/*/Write', 'Microsoft.Authorization/elevateAccess/Action')) -Action $write)) "Contributor can't assign roles"
Assert-True (-not (Test-AwaPermissionAllows -Permissions @(New-TestPermission @('*/read')) -Action $write)) "Reader can't assign roles"
Assert-True (Test-AwaPermissionAllows -Permissions @((New-TestPermission @('*') @('Microsoft.Authorization/*/Write')), (New-TestPermission @('Microsoft.Authorization/*'))) -Action $write) 'Contributor plus User Access Administrator can'
Assert-True (-not (Test-AwaPermissionAllows -Permissions @() -Action $write)) 'No permissions'
Assert-True (Test-AwaPermissionAllows -Permissions @([pscustomobject]@{ actions = @('*') }) -Action $write) 'An entry without notActions'

# ---------------------------------------------------------------- 6. deny assignments (a frozen subscription, say)
$admin = '11111111-1111-1111-1111-111111111111'
# The deny assignment Microsoft puts on a subscription it froze for inactivity, as the REST API returns it.
$frozenJson = '{"value":[{"properties":{"denyAssignmentName":"Subscription frozen due to inactivity for an year or more. Please call Microsoft Support to unfreeze","permissions":[{"actions":["*"],"notActions":["Microsoft.Authorization/*/Delete","Microsoft.Support/*/Write"],"dataActions":[],"notDataActions":[]}],"scope":"/subscriptions/11111111-2222-3333-4444-555555555555","doNotApplyToChildScopes":false,"principals":[{"id":"00000000-0000-0000-0000-000000000000","type":"SystemDefined"}],"excludePrincipals":[],"isSystemProtected":true}}]}'
$frozen = @(($frozenJson | ConvertFrom-Json).value)
$frozenName = Get-AwaBlockingDenyName -DenyAssignments $frozen -Action $write -PrincipalIds @($admin)
Assert-True ($frozenName -match 'frozen') 'A frozen subscription blocks the role step'
Assert-True ((Get-AwaSkipReason -DenyName $frozenName) -match 'froze this subscription') 'Frozen: plain-language reason'
Assert-True ($null -eq (Get-AwaBlockingDenyName -DenyAssignments $frozen -Action 'Microsoft.Authorization/roleAssignments/delete' -PrincipalIds @($admin))) 'Frozen still allows removing roles'
$excluded = ('{"properties":{"denyAssignmentName":"Managed app","permissions":[{"actions":["*"],"notActions":[]}],"principals":[{"id":"00000000-0000-0000-0000-000000000000","type":"SystemDefined"}],"excludePrincipals":[{"id":"' + $admin + '","type":"User"}]}}') | ConvertFrom-Json
Assert-True ($null -eq (Get-AwaBlockingDenyName -DenyAssignments @($excluded) -Action $write -PrincipalIds @($admin))) 'An excluded admin is not blocked'
$someoneElse = '{"properties":{"denyAssignmentName":"Someone else","permissions":[{"actions":["*"],"notActions":[]}],"principals":[{"id":"22222222-2222-2222-2222-222222222222","type":"User"}]}}' | ConvertFrom-Json
Assert-True ($null -eq (Get-AwaBlockingDenyName -DenyAssignments @($someoneElse) -Action $write -PrincipalIds @($admin))) "A deny for someone else doesn't apply"
$computeOnly = '{"properties":{"denyAssignmentName":"Compute lock","permissions":[{"actions":["Microsoft.Compute/*"]}],"principals":[{"id":"00000000-0000-0000-0000-000000000000","type":"SystemDefined"}]}}' | ConvertFrom-Json
Assert-True ($null -eq (Get-AwaBlockingDenyName -DenyAssignments @($computeOnly) -Action $write -PrincipalIds @($admin))) "A deny on other actions doesn't block roles"
$named = ('{"properties":{"denyAssignmentName":"Blueprint lock","permissions":[{"actions":["Microsoft.Authorization/*"],"notActions":[]}],"principals":[{"id":"' + $admin + '","type":"User"}]}}') | ConvertFrom-Json
Assert-Equal 'Blueprint lock' (Get-AwaBlockingDenyName -DenyAssignments @($named) -Action $write -PrincipalIds @($admin)) 'A deny naming the admin blocks'
Assert-Equal 'Blueprint lock' (Get-AwaBlockingDenyName -DenyAssignments @($named.properties) -Action $write -PrincipalIds @($admin)) 'Works without the properties wrapper'
Assert-True ((Get-AwaSkipReason -DenyName 'Blueprint lock') -match "deny assignment \('Blueprint lock'\)") 'Other deny: names it'
Assert-True ($null -eq (Get-AwaBlockingDenyName -DenyAssignments @() -Action $write -PrincipalIds @($admin))) 'No deny assignments'
Assert-True ($null -eq (Get-AwaBlockingDenyName -DenyAssignments @($named) -Action $write)) "Without the admin's ID only deny-everyone counts"

$frozenError = "The client 'admin@contoso.com' with object id '$admin' has permission to perform action 'Microsoft.Authorization/roleAssignments/write' on scope '/subscriptions/11111111-2222-3333-4444-555555555555'; however, the access is denied because of the deny assignment with name 'Subscription frozen due to inactivity for an year or more. Please call Microsoft Support to unfreeze' and Id '0123456789abcdef0123456789abcdef' at scope '/subscriptions/11111111-2222-3333-4444-555555555555'."
Assert-True ((Get-AwaSkipReason -ErrorText $frozenError) -match 'froze this subscription') 'Frozen error from the role step'
Assert-True ((Get-AwaSkipReason -ErrorText "The client 'x' does not have authorization to perform action 'Microsoft.Authorization/roleAssignments/write'") -match 'Owner or User Access Administrator') 'No permission: who can add it'
Assert-True ((Get-AwaSkipReason -ErrorText 'DenyAssignmentAuthorizationFailed') -match 'deny assignment') 'Other deny error'
Assert-True ((Get-AwaSkipReason -ErrorText ('x' * 500)).Length -lt 330) 'Long errors are shortened'

# Azure calls are replaced with a stand-in that records the request.
$script:Request = $null
$script:Reply = $null
function Invoke-AzRestMethod {
    param($Method, $Path, $Uri, $Payload)
    $script:Request = [pscustomobject]@{ Method = $Method; Path = $Path; Uri = $Uri; Payload = $Payload }
    return $script:Reply
}
$script:Reply = [pscustomobject]@{ StatusCode = 200; Content = $frozenJson }
Assert-True ((Get-AwaRoleDenyName -Scope '/subscriptions/11111111-2222-3333-4444-555555555555' -PrincipalIds @($admin)) -match 'frozen') 'Deny lookup reads the response'
Assert-True ($script:Request.Path -match '^/subscriptions/11111111-2222-3333-4444-555555555555/providers/Microsoft\.Authorization/denyAssignments\?api-version=2022-04-01&\$filter=atScope\(\)$') 'Deny lookup asks for assignments at or above the scope'
$script:Reply = [pscustomobject]@{ StatusCode = 403; Content = '{}' }
Assert-True ($null -eq (Get-AwaRoleDenyName -Scope '/subscriptions/x' -PrincipalIds @($admin))) "A deny lookup that fails doesn't block (the role step decides)"

# ---------------------------------------------------------------- 7. the association is recorded so later runs don't sign in
Assert-Equal 'PartnerAssociated-4043743' $AssociatedTag 'Association tag'
$script:Reply = [pscustomobject]@{ StatusCode = 204; Content = '' }
$script:Request = $null
Set-AwaAssociatedTag -Application ([pscustomobject]@{ Id = 'app-object-1'; Tag = @('InvokeAzureWorkloadAssociation', 'PartnerId-4043743') })
Assert-Equal 'PATCH' $script:Request.Method 'Tag: PATCH'
Assert-True ($script:Request.Uri -match '/v1\.0/applications/app-object-1$') 'Tag: on the app registration'
Assert-Equal 'InvokeAzureWorkloadAssociation,PartnerId-4043743,PartnerAssociated-4043743' (@(($script:Request.Payload | ConvertFrom-Json).tags) -join ',') 'Tag: keeps the existing tags'
$script:Request = $null
Set-AwaAssociatedTag -Application ([pscustomobject]@{ Id = 'app-object-1'; Tag = @('InvokeAzureWorkloadAssociation', 'PartnerAssociated-4043743') })
Assert-True ($null -eq $script:Request) 'Tag: nothing to do when already recorded'
Remove-Item -Path Function:\Invoke-AzRestMethod

# ---------------------------------------------------------------- 8. association decisions
$ours = '{"properties":{"partnerId":"4043743","partnerName":"Invoke, LLC","tenantId":"t","objectId":"o","state":"Active"}}'
$state = ConvertTo-AwaLinkState -StatusCode 200 -Content $ours
Assert-Equal 'Linked' $state.Status 'GET 200 is associated'
Assert-Equal '4043743' $state.PartnerId 'GET 200 partner ID'
Assert-Equal 'AlreadyAssociated' (Get-AwaLinkDecision $state) 'Ours and active: nothing to do'
Assert-Equal 'Associate' (Get-AwaLinkDecision (ConvertTo-AwaLinkState -StatusCode 404 -Content '{"error":{"code":"NotFound","message":"Partner not found"}}')) '404: associate'
Assert-Equal 'Associate' (Get-AwaLinkDecision (ConvertTo-AwaLinkState -StatusCode 400 -Content '{"code":"BadRequest","message":"No partner exists"}')) '"No partner": associate'
Assert-Equal 'OtherPartner' (Get-AwaLinkDecision (ConvertTo-AwaLinkState -StatusCode 200 -Content ($ours -replace '4043743', '1234567'))) 'Another partner: never replaced'
Assert-Equal 'Associate' (Get-AwaLinkDecision (ConvertTo-AwaLinkState -StatusCode 200 -Content ($ours -replace 'Active', 'Deleted'))) 'Deleted association: associate again'
Assert-Equal 'Error' (Get-AwaLinkDecision (ConvertTo-AwaLinkState -StatusCode 403 -Content '{"error":{"code":"AuthorizationFailed"}}')) '403: stop'
Assert-Equal 'Error' (Get-AwaLinkDecision (ConvertTo-AwaLinkState -StatusCode 0 -Content '')) 'No response: stop'

# ---------------------------------------------------------------- 9. temporary certificate and client assertion
Assert-Equal 'AQID-_8' (ConvertTo-AwaBase64Url ([byte[]](1, 2, 3, 251, 255))) 'Base64url encoding'
function ConvertFrom-TestBase64Url([string]$Text) {
    $value = $Text.Replace('-', '+').Replace('_', '/')
    switch ($value.Length % 4) { 2 { $value += '==' } 3 { $value += '=' } }
    return [Convert]::FromBase64String($value)
}
$temporary = New-AwaTemporaryCertificate -Minutes 60
try {
    $lifetime = ($temporary.NotAfter - [DateTimeOffset]::UtcNow).TotalMinutes
    Assert-True ($lifetime -gt 58 -and $lifetime -le 60) "Certificate expires within an hour ($([math]::Round($lifetime, 1)) min)"
    Assert-Equal 2048 $temporary.Rsa.KeySize 'RSA 2048'

    # Microsoft Entra ID rejects a credential whose dates fall outside its certificate's
    # (KeyCredentialsInvalidEndDate), and certificates store whole seconds.
    $certificateStart = $temporary.Certificate.NotBefore.ToUniversalTime()
    $certificateEnd = $temporary.Certificate.NotAfter.ToUniversalTime()
    Assert-Equal 0 ($temporary.NotAfter.UtcTicks % [TimeSpan]::TicksPerSecond) 'Certificate times are whole seconds'
    Assert-Equal $temporary.NotAfter.UtcDateTime.Ticks $certificateEnd.Ticks 'Certificate expiry is exactly as requested'
    Assert-True ($temporary.CredentialEnd -lt $certificateEnd) 'Credential ends before its certificate'
    Assert-True ($temporary.CredentialStart -gt $certificateStart) 'Credential starts after its certificate'
    Assert-True ($temporary.CredentialStart -lt [DateTime]::UtcNow) 'Credential can be used straight away'
    Assert-True (($temporary.CredentialEnd - [DateTime]::UtcNow).TotalMinutes -gt 55) 'Credential lasts long enough to sign in'

    $publicKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($temporary.Certificate)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    $thumb256 = ConvertTo-AwaBase64Url $sha256.ComputeHash($temporary.Certificate.RawData)
    $sha256.Dispose()
    foreach ($case in @(
            @{ Algorithm = 'PS256'; Padding = [System.Security.Cryptography.RSASignaturePadding]::Pss },
            @{ Algorithm = 'RS256'; Padding = [System.Security.Cryptography.RSASignaturePadding]::Pkcs1 })) {
        $alg = $case.Algorithm
        $now = [DateTimeOffset]::UtcNow
        $assertion = New-AwaClientAssertion -TenantId 'tenant-1' -ClientId 'client-1' -Certificate $temporary.Certificate -Rsa $temporary.Rsa -Now $now -Algorithm $alg
        $parts = $assertion.Split('.')
        Assert-Equal 3 $parts.Count "$($alg): three parts"
        $header = [Text.Encoding]::UTF8.GetString((ConvertFrom-TestBase64Url $parts[0])) | ConvertFrom-Json
        $payload = [Text.Encoding]::UTF8.GetString((ConvertFrom-TestBase64Url $parts[1])) | ConvertFrom-Json
        Assert-Equal $alg $header.alg "$($alg): header algorithm"
        if ($alg -eq 'PS256') {
            Assert-Equal $thumb256 ([string]$header.'x5t#S256') 'PS256: SHA-256 thumbprint'
            Assert-True ($null -eq $header.PSObject.Properties['x5t']) 'PS256: no SHA-1 thumbprint'
        } else {
            Assert-Equal (ConvertTo-AwaBase64Url $temporary.Certificate.GetCertHash()) ([string]$header.x5t) 'RS256: SHA-1 thumbprint'
        }
        Assert-Equal 'https://login.microsoftonline.com/tenant-1/oauth2/v2.0/token' $payload.aud "$($alg): audience"
        Assert-Equal 'client-1' $payload.iss "$($alg): issuer"
        Assert-Equal 'client-1' $payload.sub "$($alg): subject"
        Assert-Equal 600 ([long]$payload.exp - [long]$payload.nbf) "$($alg): valid for ten minutes"
        Assert-True ([long]$payload.nbf -lt $now.ToUnixTimeSeconds()) "$($alg): valid now"
        $valid = $publicKey.VerifyData([Text.Encoding]::UTF8.GetBytes($parts[0] + '.' + $parts[1]), (ConvertFrom-TestBase64Url $parts[2]), [System.Security.Cryptography.HashAlgorithmName]::SHA256, $case.Padding)
        Assert-True $valid "$($alg): signature verifies with the certificate's public key"
    }
    $first = New-AwaClientAssertion -TenantId 'tenant-1' -ClientId 'client-1' -Certificate $temporary.Certificate -Rsa $temporary.Rsa
    $second = New-AwaClientAssertion -TenantId 'tenant-1' -ClientId 'client-1' -Certificate $temporary.Certificate -Rsa $temporary.Rsa
    Assert-True ($first -ne $second) 'Each assertion is unique'
    Assert-Equal 'PS256' ([Text.Encoding]::UTF8.GetString((ConvertFrom-TestBase64Url $first.Split('.')[0])) | ConvertFrom-Json).alg 'PS256 is the default'
} finally {
    $temporary.Rsa.Dispose()
}

# ---------------------------------------------------------------- 10. the setup script stays honest
$text = Get-Content -LiteralPath $setup -Raw
Assert-True ($text -notmatch 'New-AzADAppFederatedCredential') 'No federated credential is ever created'
Assert-True ($text -notmatch '(?i)SecretText|-PasswordCredential|AddPassword') 'No password is ever created'
Assert-True ($text -notmatch '(?i)Write-Host\s+\$token|Write-Host\s+\$certificateValue') 'Token and certificate are never printed'
Assert-True ($text -match 'Remove-AwaCredentials -Application \$app -ServicePrincipal \$sp\s*\r?\n\s*\$temporary\.Rsa\.Dispose\(\)') 'Certificate is removed in a finally block'
Assert-Equal 1 ([regex]::Matches($text, 'New-AzADAppCredential ').Count) 'Only one place adds a credential'
Assert-True ($text -match 'New-AzADAppCredential [^\r\n]*-StartDate \$temporary\.CredentialStart -EndDate \$temporary\.CredentialEnd') 'The credential uses dates inside its certificate'
Assert-True ($text -match '(?s)if \(\$alreadyAssociated\) \{.*?\} else \{\s*\r?\n\s*\$temporary = New-AwaTemporaryCertificate') 'Once associated, later runs never sign in'

# ---------------------------------------------------------------- result
Write-Host ''
Write-Host "PowerShell $($PSVersionTable.PSVersion): $($script:Passed) checks passed, $($script:Failures.Count) failed."
foreach ($failure in $script:Failures) { Write-Host "  FAIL: $failure" -ForegroundColor Red }
if ($script:Failures.Count -gt 0) { exit 1 }
exit 0
