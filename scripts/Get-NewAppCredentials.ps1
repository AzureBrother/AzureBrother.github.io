<#
.SYNOPSIS
  Lists credentials added to apps and service principals in the last N hours. Read-only.
.NOTES
  Module: Microsoft.Graph.Authentication
  Scope: AuditLog.Read.All, plus a role such as Reports Reader or Security Reader.
  Audit log retention: 7 days (Entra Free), 30 days (Entra ID P1/P2).
#>
[CmdletBinding()]
param(
    [ValidateRange(1,720)][int]$Hours = 24,
    [string]$OutputFolder = 'C:\temp'
)

$ErrorActionPreference = 'Stop'

$context = Get-MgContext
if (-not $context -or -not ($context.Scopes | Where-Object { $_ -in 'AuditLog.Read.All','Directory.Read.All' })) {
    Connect-MgGraph -Scopes 'AuditLog.Read.All' -NoWelcome
}

$since = (Get-Date).ToUniversalTime().AddHours(-$Hours).ToString('yyyy-MM-ddTHH:mm:ssZ')
$uri = "https://graph.microsoft.com/v1.0/auditLogs/directoryAudits?`$filter=activityDateTime ge $since and category eq 'ApplicationManagement'"

$results = while ($uri) {
    $page = Invoke-MgGraphRequest -Method GET -Uri $uri -OutputType PSObject
    foreach ($e in $page.value) {
        if ($e.result -ne 'success') { continue }
        if ($e.activityDisplayName -ne 'Add service principal credentials' -and
            $e.activityDisplayName -notlike '*Certificates and secrets management*') { continue }

        $target = @($e.targetResources)[0]
        $change = $target.modifiedProperties | Where-Object displayName -eq 'KeyDescription'
        if (-not $change) { continue }
        $old = @(if (-not [string]::IsNullOrWhiteSpace($change.oldValue)) { try { $change.oldValue | ConvertFrom-Json } catch { @($change.oldValue) } })
        $new = @(if (-not [string]::IsNullOrWhiteSpace($change.newValue)) { try { $change.newValue | ConvertFrom-Json } catch { @($change.newValue) } })
        foreach ($added in $new | Where-Object { $_ -and $old -notcontains $_ }) {
            [pscustomobject]@{
                TimeUtc    = $e.activityDateTime
                Target     = $target.displayName
                TargetType = $target.type
                TargetId   = $target.id
                Credential = if ($added -match 'KeyType=Password') { 'SECRET' } else { 'Certificate or key' }
                AddedBy    = if ($e.initiatedBy.user) { $e.initiatedBy.user.userPrincipalName } else { $e.initiatedBy.app.displayName }
                ActorType  = if ($e.initiatedBy.user) { 'User' } else { 'App' }
                Details    = $added
            }
        }
    }
    $uri = $page.'@odata.nextLink'
}

if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder | Out-Null }
$timestamp = Get-Date -Format 'yyyyMMdd'
$csv = Join-Path $OutputFolder "NewAppCredentials_$timestamp.csv"
if ($results) {
    $results | Format-Table TimeUtc, Target, Credential, AddedBy -AutoSize
    $results | Export-Csv -Path $csv -NoTypeInformation -Append -Encoding UTF8
    Write-Host "Appended to $csv"
} else {
    Write-Host "No credentials added in the last $Hours hours."
}
