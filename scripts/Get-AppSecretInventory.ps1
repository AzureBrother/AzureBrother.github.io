<#
.SYNOPSIS
  Read-only inventory of Entra ID apps that hold a client secret or high/risky Microsoft Graph
  (and Exchange Online) application permissions, with owners and risk classification.
.NOTES
  Module: Microsoft.Graph.Authentication
  Scopes: Application.Read.All, User.ReadBasic.All (owner names)
          AuditLog.Read.All only with -IncludeSignInActivity (also needs Reports Reader or Security Reader, and Entra ID P1/P2)
#>
[CmdletBinding()]
param(
    [switch]$IncludeSignInActivity,
    [string]$OutputFolder = 'C:\temp'
)

$ErrorActionPreference = 'Stop'

# Reuse the current Graph session; sign in only if a needed scope is missing.
$needed = [ordered]@{
    'Application.Read.All' = @('Application.Read.All','Application.ReadWrite.All','Directory.Read.All','Directory.ReadWrite.All')
    'User.ReadBasic.All'   = @('User.ReadBasic.All','User.Read.All','User.ReadWrite.All','Directory.Read.All','Directory.ReadWrite.All')
}
if ($IncludeSignInActivity) { $needed['AuditLog.Read.All'] = @('AuditLog.Read.All') }

$context = Get-MgContext
$missing = @($needed.Keys | Where-Object { -not ($needed[$_] | Where-Object { $context.Scopes -contains $_ }) })
if (-not $context -or $missing.Count) {
    Write-Host "Signing in. Missing scopes: $($missing -join ', ')"
    Connect-MgGraph -Scopes @($needed.Keys) -NoWelcome
}

function Get-GraphAll {
    param([string]$Uri)
    while ($Uri) {
        $page = Invoke-MgGraphRequest -Method GET -Uri $Uri -OutputType PSObject
        $page.value
        $Uri = $page.'@odata.nextLink'
    }
}

$v1 = 'https://graph.microsoft.com/v1.0'
$tenantId = (Get-MgContext).TenantId

Write-Host 'Reading app registrations and service principals...'
$apps = @(Get-GraphAll "$v1/applications?`$select=id,appId,displayName,passwordCredentials,keyCredentials&`$top=999")
$sps  = @(Get-GraphAll "$v1/servicePrincipals?`$select=id,appId,displayName,accountEnabled,appOwnerOrganizationId,passwordCredentials,keyCredentials&`$top=999")

# Tier 0 / Critical Microsoft Graph application permissions (privilege escalation, credential/role/policy/device takeover)
$criticalRegex = '^(?:' + (@(
    'AppRoleAssignment\.ReadWrite\.All',
    'RoleManagement\.ReadWrite\.Directory',
    'RoleManagementPolicy\.ReadWrite\.Directory',
    'RoleAssignmentSchedule\.ReadWrite\.Directory',
    'RoleEligibilitySchedule\.ReadWrite\.Directory',
    'Application\.ReadWrite\.All',
    'Directory\.ReadWrite\.All',
    'DelegatedPermissionGrant\.ReadWrite\.All',
    'PrivilegedAccess\.ReadWrite\..+',
    'UserAuthenticationMethod\.ReadWrite\.All',
    'User-PasswordProfile\.ReadWrite\.All',
    'User\.EnableDisableAccount\.All',
    'User\.ReadWrite\.All',
    'Group\.ReadWrite\.All',
    'GroupMember\.ReadWrite\.All',
    'AdministrativeUnit\.ReadWrite\.All',
    'Policy\.ReadWrite\..+',
    'Domain\.ReadWrite\.All',
    'Organization\.ReadWrite\.All',
    'IdentityProvider\.ReadWrite\.All',
    'TrustFrameworkKeySet\.ReadWrite\.All',
    'EntitlementManagement\.ReadWrite\.All',
    'DeviceManagementConfiguration\.ReadWrite\.All',
    'DeviceManagementManagedDevices\.PrivilegedOperations\.All',
    'DeviceManagementManagedDevices\.ReadWrite\.All',
    'DeviceManagementApps\.ReadWrite\.All',
    'DeviceManagementRBAC\.ReadWrite\.All',
    'DeviceManagementScripts\.ReadWrite\.All',
    'DeviceManagementServiceConfig\.ReadWrite\.All',
    'Device\.ReadWrite\.All',
    'BitLockerKey\.Read\.All',
    'SecurityActions\.ReadWrite\.All',
    'SecurityEvents\.ReadWrite\.All',
    'Exchange\.ManageAsApp'
) -join '|') + ')$'

# Mail-related application permissions on Microsoft Graph and Exchange Online
$mailRegex = '^(?:Mail\.|MailboxSettings\.|full_access_as_app|IMAP\.|POP\.|SMTP\.)'

# High-risk data access & broad write permissions (plus any other *.ReadWrite.All / *.FullControl.All catch-all)
$highRiskRegex = '^(?:' + (@(
    'Mail\..+',
    'MailboxSettings\..+',
    'full_access_as_app',
    'IMAP\..+',
    'POP\..+',
    'SMTP\..+',
    'Files\.Read\.All',
    'Files\.ReadWrite\.All',
    'Sites\.Read\.All',
    'Sites\.ReadWrite\.All',
    'Sites\.Manage\.All',
    'Sites\.FullControl\.All',
    'Chat\.Read\.All',
    'Chat\.ReadWrite\.All',
    'ChannelMessage\.Read\.All',
    'ChannelMessage\.ReadWrite\.All',
    'Team\.ReadWrite\.All',
    'TeamMember\.ReadWrite\.All',
    'TeamsAppInstallation\.ReadWrite.+',
    'Calls\.AccessMedia\.All',
    'OnlineMeetings\.ReadWrite\.All',
    'Notes\.Read\.All',
    'Notes\.ReadWrite\.All',
    'Calendars\.Read',
    'Calendars\.ReadWrite',
    'Contacts\.Read',
    'Contacts\.ReadWrite',
    'Application\.ReadWrite\.OwnedBy',
    'UserAuthenticationMethod\.Read\.All',
    'AuditLog\.Read\.All',
    'ThreatHunting\.Read\.All',
    'IdentityRiskEvent\.ReadWrite\.All',
    'IdentityRiskyUser\.ReadWrite\.All',
    'IdentityRiskyServicePrincipal\.ReadWrite\.All',
    'SecurityIncident\.ReadWrite\.All',
    'SecurityAlert\.ReadWrite\.All',
    'ServicePrincipalEndpoint\.ReadWrite\.All',
    '.+\.ReadWrite\.All',
    '.+\.FullControl\.All'
) -join '|') + ')$'

# Collect Critical, High-Risk, and Mail application permissions on Microsoft Graph and Exchange Online
$criticalPerms = @{}
$highRiskPerms = @{}
$mailPerms     = @{}

foreach ($resourceAppId in '00000003-0000-0000-c000-000000000000','00000002-0000-0ff1-ce00-000000000000') {
    $resource = $sps | Where-Object appId -eq $resourceAppId
    if (-not $resource) { continue }
    $roles = @{}
    $detail = Invoke-MgGraphRequest -Method GET -Uri "$v1/servicePrincipals/$($resource.id)?`$select=appRoles" -OutputType PSObject
    foreach ($r in $detail.appRoles) { $roles["$($r.id)"] = $r.value }
    foreach ($a in Get-GraphAll "$v1/servicePrincipals/$($resource.id)/appRoleAssignedTo?`$top=999") {
        $name = $roles["$($a.appRoleId)"]
        if (-not $name) { continue }
        $pidKey = "$($a.principalId)"
        if ($name -match $mailRegex) {
            $mailPerms[$pidKey] = @($mailPerms[$pidKey]) + $name | Where-Object { $_ }
        }
        if ($name -match $criticalRegex) {
            $criticalPerms[$pidKey] = @($criticalPerms[$pidKey]) + $name | Where-Object { $_ }
        } elseif ($name -match $highRiskRegex) {
            $highRiskPerms[$pidKey] = @($highRiskPerms[$pidKey]) + $name | Where-Object { $_ }
        }
    }
}

# SAML signing certificates also create a password entry on the service principal; exclude them.
function Get-ClientSecret {
    param($Object)
    $signing = @($Object.keyCredentials | Where-Object usage -eq 'Sign' | ForEach-Object { "$($_.customKeyIdentifier)" })
    $Object.passwordCredentials | Where-Object { $_ -and -not ($_.customKeyIdentifier -and $signing -contains "$($_.customKeyIdentifier)") }
}

$signIns = @{}
if ($IncludeSignInActivity) {
    foreach ($s in Get-GraphAll 'https://graph.microsoft.com/beta/reports/servicePrincipalSignInActivities') {
        $signIns[$s.appId] = $s.lastSignInActivity.lastSignInDateTime
    }
}

$appByAppId = @{}; foreach ($a in $apps) { $appByAppId[$a.appId] = $a }
$spByAppId  = @{}; foreach ($s in $sps)  { $spByAppId[$s.appId]  = $s }
$allAppIds  = @($appByAppId.Keys) + @($spByAppId.Keys) | Sort-Object -Unique
$runTime    = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

$results = foreach ($appId in $allAppIds) {
    $app = $appByAppId[$appId]; $sp = $spByAppId[$appId]
    $appSecrets = @(if ($app) { Get-ClientSecret $app })
    $spSecrets  = @(if ($sp)  { Get-ClientSecret $sp })
    $crit       = @(if ($sp)  { $criticalPerms["$($sp.id)"] }) | Where-Object { $_ } | Sort-Object -Unique
    $high       = @(if ($sp)  { $highRiskPerms["$($sp.id)"] }) | Where-Object { $_ } | Sort-Object -Unique
    $mail       = @(if ($sp)  { $mailPerms["$($sp.id)"] })     | Where-Object { $_ } | Sort-Object -Unique
    $secrets    = $appSecrets + $spSecrets
    if (-not $secrets -and -not $crit -and -not $high) { continue }

    $owners = @(
        if ($app) { Get-GraphAll "$v1/applications/$($app.id)/owners?`$select=id,displayName,userPrincipalName" }
        if ($sp)  { Get-GraphAll "$v1/servicePrincipals/$($sp.id)/owners?`$select=id,displayName,userPrincipalName" }
    ) | ForEach-Object { if ($_.userPrincipalName) { $_.userPrincipalName } elseif ($_.displayName) { $_.displayName } else { $_.id } } | Sort-Object -Unique

    $federated = if ($app) { @(Get-GraphAll "$v1/applications/$($app.id)/federatedIdentityCredentials").Count } else { 0 }
    $now = (Get-Date).ToUniversalTime()
    $riskTier = if ($crit) { 'Critical' } elseif ($high) { 'High' } else { 'SecretOnly' }

    [pscustomobject]@{
        RunTimeUtc          = $runTime
        RiskTier            = $riskTier
        DisplayName         = if ($app) { $app.displayName } else { $sp.displayName }
        AppId               = $appId
        Registration        = if ($app) { 'This tenant' } elseif ($sp.appOwnerOrganizationId -eq $tenantId) { 'This tenant (no app object)' } else { 'External publisher' }
        Enabled             = if ($sp) { $sp.accountEnabled } else { 'No service principal' }
        ActiveSecrets       = @($secrets | Where-Object { ([datetime]$_.endDateTime).ToUniversalTime() -gt $now }).Count
        ExpiredSecrets      = @($secrets | Where-Object { ([datetime]$_.endDateTime).ToUniversalTime() -le $now }).Count
        SecretsOnSP         = $spSecrets.Count
        LatestExpiry        = ($secrets | ForEach-Object { [datetime]$_.endDateTime } | Sort-Object | Select-Object -Last 1)
        Certificates        = @(if ($app) { $app.keyCredentials }).Count
        FederatedCreds      = $federated
        CriticalPermissions = $crit -join '; '
        HighRiskPermissions = $high -join '; '
        MailPermissions     = $mail -join '; '
        Owners              = $owners -join '; '
        OwnerCount          = @($owners).Count
        LastSignInUtc       = if ($IncludeSignInActivity) { $signIns[$appId] } else { 'Not collected' }
    }
}

# Sort Critical first, then High, then SecretOnly
$tierOrder = @{ 'Critical' = 0; 'High' = 1; 'SecretOnly' = 2 }
$results = @($results | Sort-Object { $tierOrder[$_.RiskTier] }, { -$_.ActiveSecrets }, DisplayName)

if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder | Out-Null }
$timestamp = Get-Date -Format 'yyyyMMdd'
$csv = Join-Path $OutputFolder "AppSecretInventory_$timestamp.csv"
if ($results) {
    $results | Export-Csv -Path $csv -NoTypeInformation -Append -Encoding UTF8
    $critCount = @($results | Where-Object RiskTier -eq 'Critical').Count
    $highCount = @($results | Where-Object RiskTier -eq 'High').Count
    Write-Host "$(@($results).Count) apps appended to $csv (Critical: $critCount, High: $highCount)"
} else {
    Write-Host 'No apps with secrets or high/risky application permissions found.'
}
