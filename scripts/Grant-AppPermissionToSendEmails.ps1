<#
.SYNOPSIS
    Configures Exchange RBAC for Applications to grant Mail.Send permissions
    restricted strictly to a single target mailbox.
.DESCRIPTION
    Connects to Exchange Online, registers the Microsoft Entra ID Service Principal
    inside Exchange Online (if not already present), defines a granular Management Scope
    targeting only the chosen mailbox, and creates a scoped Management Role Assignment
    for 'Application Mail.Send'.

    Once replicated and verified, remove the tenant-wide Microsoft Graph 'Mail.Send'
    (Application) permission from the application in Entra ID so it can no longer send
    emails from all mailboxes.
.NOTES
    Prerequisites:
    - Install-Module ExchangeOnlineManagement -Force
    - Exchange Administrator or Global Administrator privileges.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TargetMailbox,   # e.g. 'notifications@contoso.com'
    [Parameter(Mandatory)][string]$AppClientId,     # Application (Client) ID from Entra ID
    [Parameter(Mandatory)][string]$AppObjectId,     # Enterprise Application (Service Principal) Object ID, NOT App Registration ID
    [string]$DisplayName = 'Scoped Mail Sender App'
)

$ErrorActionPreference = 'Stop'

# Generate clean, unique resource names based on the target mailbox (max 64 chars for EXO)
$SanitizedMailbox = ($TargetMailbox -replace '[^a-zA-Z0-9]', '_')
$ScopeName        = "RestrictiveMailSendScope_$SanitizedMailbox"
$AssignmentName   = "MailSendAssignment_$SanitizedMailbox"
if ($ScopeName.Length -gt 64)      { $ScopeName      = $ScopeName.Substring(0, 64) }
if ($AssignmentName.Length -gt 64) { $AssignmentName = $AssignmentName.Substring(0, 64) }

# Step 1: Connect to Exchange Online
Write-Host 'Connecting to Exchange Online...' -ForegroundColor Cyan
$existingConnection = Get-ConnectionInformation -ErrorAction SilentlyContinue |
    Where-Object { $_.State -eq 'Connected' }
if ($existingConnection) {
    Write-Host "Active Exchange Online session detected ($($existingConnection[0].UserPrincipalName))." -ForegroundColor Green
} else {
    Connect-ExchangeOnline -ShowBanner:$false -ErrorAction Stop
}

# Step 1b: Validate target mailbox
Write-Host "`n[Step 1b] Validating target mailbox '$TargetMailbox'..." -ForegroundColor Cyan
$mailbox = Get-EXOMailbox -Identity $TargetMailbox -ErrorAction Stop
$TargetUpn = $mailbox.UserPrincipalName
Write-Host "Resolved mailbox: $($mailbox.DisplayName) (UPN: $TargetUpn, PrimarySmtp: $($mailbox.PrimarySmtpAddress), Type: $($mailbox.RecipientTypeDetails))" -ForegroundColor Green

# Step 2: Register or verify Service Principal in Exchange Online
Write-Host "`n[Step 2] Verifying Service Principal in Exchange Online..." -ForegroundColor Cyan
$servicePrincipal = Get-ServicePrincipal -Identity $AppClientId -ErrorAction SilentlyContinue
$spCreatedNow = $false
if ($null -eq $servicePrincipal) {
    Write-Host 'Service Principal not found in Exchange. Registering...' -ForegroundColor Yellow
    $servicePrincipal = New-ServicePrincipal -AppId $AppClientId -ObjectId $AppObjectId -DisplayName $DisplayName -ErrorAction Stop
    $spCreatedNow = $true
    Write-Host "Registered Service Principal: $($servicePrincipal.DisplayName)" -ForegroundColor Green
} else {
    Write-Host "Service Principal already registered: $($servicePrincipal.DisplayName) (Identity: $($servicePrincipal.Identity))" -ForegroundColor Green
}

# Step 3: Create or verify Custom Management Scope (UserPrincipalName is the supported filter property)
Write-Host "`n[Step 3] Verifying Custom Management Scope..." -ForegroundColor Cyan
$escapedUpn = $TargetUpn.Replace("'", "''")
$RecipientFilter = "UserPrincipalName -eq '$escapedUpn'"
$scope = Get-ManagementScope -Identity $ScopeName -ErrorAction SilentlyContinue
$scopeCreatedNow = $false
if ($null -eq $scope) {
    $scope = New-ManagementScope -Name $ScopeName -RecipientRestrictionFilter $RecipientFilter -ErrorAction Stop
    $scopeCreatedNow = $true
    Write-Host "Created Management Scope: '$ScopeName'" -ForegroundColor Green
} else {
    Write-Host "Management Scope '$ScopeName' already exists (Filter: $($scope.RecipientFilter))." -ForegroundColor Yellow
    if ($scope.RecipientFilter -ne $RecipientFilter) {
        Write-Warning "Existing scope filter '$($scope.RecipientFilter)' differs from expected '$RecipientFilter'."
    }
}

# Step 4: Create or verify scoped Role Assignment for 'Application Mail.Send'
$roleName = 'Application Mail.Send'
Write-Host "`n[Step 4] Assigning '$roleName' Role with custom Scope..." -ForegroundColor Cyan
$existingAssignment = Get-ManagementRoleAssignment -Role $roleName -RoleAssignee $servicePrincipal.Identity -ErrorAction SilentlyContinue |
    Where-Object { $_.CustomResourceScope -eq $scope.Name }
if ($null -eq $existingAssignment) {
    $existingAssignment = Get-ManagementRoleAssignment -Identity $AssignmentName -ErrorAction SilentlyContinue
}

if ($null -eq $existingAssignment) {
    $maxRetries = if ($spCreatedNow -or $scopeCreatedNow) { 3 } else { 1 }
    for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
        try {
            $assignment = New-ManagementRoleAssignment -Name $AssignmentName `
                                                       -Role $roleName `
                                                       -App $servicePrincipal.Identity `
                                                       -CustomResourceScope $scope.Name `
                                                       -ErrorAction Stop
            Write-Host "Created Role Assignment: '$($assignment.Name)'" -ForegroundColor Green
            break
        } catch {
            if ($attempt -lt $maxRetries) {
                Write-Warning "Attempt $attempt/$maxRetries failed ($($_.Exception.Message)). Waiting 10s for EXO replication..."
                Start-Sleep -Seconds 10
            } else {
                throw
            }
        }
    }
} else {
    Write-Host "Role Assignment already exists: '$($existingAssignment.Name)' (Scope: $($existingAssignment.CustomResourceScope))." -ForegroundColor Yellow
}

# Step 5: Verify authorization
Write-Host "`n[Step 5] Verifying Service Principal Authorization on '$TargetUpn'..." -ForegroundColor Cyan
$authResult = Test-ServicePrincipalAuthorization -Identity $servicePrincipal.Identity -Resource $TargetUpn
if ($authResult) {
    $authResult | Format-Table RoleName, GrantedPermissions, AllowedResourceScope, ScopeType, InScope -AutoSize
} else {
    Write-Warning 'Test-ServicePrincipalAuthorization returned no results yet. Wait a few minutes for EXO replication and re-test.'
}

Write-Host "`nConfiguration complete!" -ForegroundColor Green
Write-Host 'IMPORTANT 1: Changes to Exchange Online RBAC can take 15-60 minutes (up to 2 hours) to take effect for Graph API calls.' -ForegroundColor Yellow
Write-Host "IMPORTANT 2: RBAC for Applications is ADDITIVE with Entra ID API permissions. Once verified, REMOVE tenant-wide Microsoft Graph 'Mail.Send' (Application) from this app in Entra ID, or it will still be able to send emails from ALL mailboxes." -ForegroundColor Yellow
