<#
.SYNOPSIS
  LAB DEMO ONLY. Signs in as an app with its client secret and searches one test mailbox's
  subject line for matching phrases. Scoped to a single mailbox on purpose.
.NOTES
  Module: Microsoft.Graph.Authentication
  Permission: Mail.Read (Application). Read-only. No user, no MFA.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TenantId,   # Tenant ID or verified domain (e.g. 'contoso.com')
    [Parameter(Mandatory)][string]$AppId,      # Application (Client) ID
    [Parameter(Mandatory)][string]$Mailbox,    # Single lab mailbox UPN (e.g. 'labuser@contoso.com')
    [string[]]$MatchPhrases = @('secret', 'login', 'credentials'),
    [switch]$SaveBodyToCsv,                    # Also save the message body to the CSV
    [string]$OutputFolder = 'C:\temp'
)

$ErrorActionPreference = 'Stop'

# Reuse the session only if it is this app, app-only, with Mail.Read.
$context = Get-MgContext
if (-not $context -or $context.AuthType -ne 'AppOnly' -or $context.ClientId -ne $AppId -or $context.Scopes -notcontains 'Mail.Read') {
    $cred = Get-Credential -UserName $AppId -Message 'Paste the client secret as the password'
    Connect-MgGraph -TenantId $TenantId -ClientSecretCredential $cred -NoWelcome
}

# $filter on subject only - no ConsistencyLevel/eventual needed, unlike $search.
$clauses = $MatchPhrases | ForEach-Object { "contains(subject,'$($_.Replace("'","''"))')" }
$filter = [uri]::EscapeDataString($clauses -join ' or ')
$uri = "https://graph.microsoft.com/v1.0/users/$Mailbox/messages?`$filter=$filter&`$select=subject,from,receivedDateTime,body&`$top=50"

$found = while ($uri) {
    $page = Invoke-MgGraphRequest -Method GET -Uri $uri -Headers @{
        Prefer = 'outlook.body-content-type="text"'
    } -OutputType PSObject
    $page.value
    $uri = $page.'@odata.nextLink'
}

$matches = $found | Sort-Object { [datetime]$_.receivedDateTime } -Descending

if (-not $matches) {
    Write-Host "No email in $Mailbox matching: $($MatchPhrases -join ', ')"
    return
}

if (-not (Test-Path $OutputFolder)) { New-Item -ItemType Directory -Path $OutputFolder | Out-Null }
$timestamp = Get-Date -Format 'yyyyMMdd'
$csv = Join-Path $OutputFolder "secrets_$timestamp.csv"
$runTime = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

foreach ($mail in $matches) {
    Write-Host "`n--------------------------------------------------"
    Write-Host "Subject : $($mail.subject)"
    Write-Host "From    : $($mail.from.emailAddress.address)"
    Write-Host "Received: $($mail.receivedDateTime)"
    Write-Host "`n$($mail.body.content)"

    [pscustomobject]@{
        RunTimeUtc = $runTime
        AppId      = $AppId
        Mailbox    = $Mailbox
        Received   = $mail.receivedDateTime
        From       = $mail.from.emailAddress.address
        Subject    = $mail.subject
        Body       = if ($SaveBodyToCsv) { $mail.body.content } else { 'Not saved' }
    } | Export-Csv -Path $csv -NoTypeInformation -Append -Encoding UTF8
}
Write-Host "`n$($matches.Count) matching message(s) appended to $csv"
