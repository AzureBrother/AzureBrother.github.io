# Stolen App Secrets Skip MFA: How to Find, Alert, Block, and Scope Entra ID App Credentials

Most organizations spend years locking down **human** sign-ins with phishing-resistant MFA, Conditional Access, and Privileged Identity Management. Yet in many Microsoft Entra ID tenants, a single copied application client secret can still sign in as a non-human workload identity - **with no user, no password prompt, and no MFA challenge**.

If that application also holds tenant-wide Microsoft Graph permissions such as `Mail.Read`, `Mail.Send`, or directory write roles, a leaked secret turns into silent, tenant-wide data access—and potentially a planted second credential on another application so that rotating only the compromised secret does not evict the attacker.

<!-- TODO: Once the YouTube video is public, replace this callout with the clickable thumbnail:
If you prefer a visual walkthrough, watch the full demo on the **Azure Brother** YouTube channel:

[![Watch the video](https://img.youtube.com/vi/YOUR_VIDEO_ID/maxresdefault.jpg)](https://youtu.be/YOUR_VIDEO_ID)
-->

> **Video walkthrough:** *Stolen App Secrets Skip MFA. Find Yours Now* - coming soon on the <a href="https://www.youtube.com/@Azure.Brother" target="_blank" rel="noopener noreferrer">Azure Brother YouTube channel</a>.

---

## Why This Matters: From One Copied Secret to Persistence

Application credentials are not protected by interactive MFA. When an attacker obtains a valid client secret (from a vendor integration database, a Git repository, a CI/CD log, or a config file), Microsoft Entra ID validates the credential and issues an access token directly.

In real-world campaigns such as **Storm-3429** (the Ivanti ITSM integration campaign reported by Microsoft Threat Intelligence in December 2026), stolen integration secrets followed a predictable escalation path:

1. **Credential Exposure** — Integration client secrets are exposed upstream or in storage.
2. **Initial Access** — The attacker authenticates directly as the application from changing cloud IPs. No user, no MFA.
3. **Discovery** — Microsoft Graph queries map users, groups, roles, applications, and devices.
4. **Persistence & Collection** — Depending on permissions, attackers add **new secrets or certificates** to other apps or service principals, pull Azure storage keys or AKS credentials, or search mailboxes for keywords like `password`, `secret`, and `API key`.

Because of step 4, **rotating the first stolen secret is not enough**. You need a repeatable 4-step defense: **Inventory → Alert → Block → Scope**.

---

## Step 1: Inventory Every App with Secrets, High-Risk API Permissions, and Missing Owners

Manually clicking through hundreds of App Registrations and Enterprise Applications in the Entra admin center does not scale. Instead, run a read-only Microsoft Graph inventory that flags:

- Every App Registration and Service Principal holding a **client secret** (excluding SAML token-signing certificates, which also create a `passwordCredentials` entry on service principals).
- Every Service Principal holding **Critical (Tier 0)** Microsoft Graph / Exchange Online application permissions (e.g., `AppRoleAssignment.ReadWrite.All`, `RoleManagement.ReadWrite.Directory`, `Application.ReadWrite.All`, `Directory.ReadWrite.All`, `UserAuthenticationMethod.ReadWrite.All`, `Policy.ReadWrite.*`, `User.ReadWrite.All`, `Group.ReadWrite.All`, `DeviceManagement*.ReadWrite.All`, `Exchange.ManageAsApp`).
- Every Service Principal holding **High-Risk** data or broad write permissions — including **mail** (`Mail.*`, `MailboxSettings.*`, `full_access_as_app`, `IMAP.*`, `POP.*`, `SMTP.*`), **Files/SharePoint** (`Files.Read*.All`, `Sites.*`), **Teams** (`Chat.Read*.All`, `ChannelMessage.Read*.All`), `AuditLog.Read.All`, and any other `*.ReadWrite.All` or `*.FullControl.All` Graph permission.
- **Owners** (highlighting ownerless apps), certificates, federated identity credentials, secret expiration dates, risk tier (`Critical`, `High`, or `SecretOnly`), and optionally last sign-in activity.

### Download & Run

Download the read-only inventory script from this repository:
👉 <a href="https://github.com/AzureBrother/AzureBrother.github.io/blob/main/scripts/Get-AppSecretInventory.ps1" target="_blank" rel="noopener noreferrer">Get-AppSecretInventory.ps1</a>

**Prerequisites:**
- Module: `Microsoft.Graph.Authentication`
- Delegated scopes: `Application.Read.All`, `User.ReadBasic.All`
- Optional `-IncludeSignInActivity` switch: adds `AuditLog.Read.All` and requires **Entra ID P1/P2** plus a role such as **Reports Reader** or **Security Reader**.

```powershell
# Basic read-only inventory (exports CSV to C:\temp by default)
.\Get-AppSecretInventory.ps1

# Include last sign-in activity (requires Entra ID P1/P2 + Reports/Security Reader)
.\Get-AppSecretInventory.ps1 -IncludeSignInActivity -OutputFolder "C:\temp"
```

> **Priority triage tip:** Remediate rows with **`RiskTier = Critical`** or **Mail/High-Risk permissions + Active secret + `OwnerCount = 0`** first, and pay special attention to any non-zero **`SecretsOnSP`** (credentials added directly to a Service Principal). Always treat app owners as privileged, because an owner can add new credentials to the application.

---

## Step 2: Alert on Every New Credential Added

Checking Entra ID audit logs manually in the portal is slow and hides the exact credential payload unless you drill into every event.

### Option A (Recommended): KQL Alert in Log Analytics / Microsoft Sentinel

If you stream Entra ID `AuditLogs` to Log Analytics or Microsoft Sentinel, create a scheduled alert rule on credential additions:

```kusto
AuditLogs
| where Category == "ApplicationManagement"
| where Result == "success"
| where OperationName has "Certificates and secrets management"
    or OperationName == "Add service principal credentials"
| extend Actor = coalesce(
    tostring(InitiatedBy.user.userPrincipalName),
    tostring(InitiatedBy.app.displayName)
)
| extend ActorType = iff(isnotempty(tostring(InitiatedBy.user.id)), "User", "App")
| project TimeGenerated, OperationName, Actor, ActorType,
          Target = tostring(TargetResources[0].displayName),
          TargetType = tostring(TargetResources[0].type),
          ModifiedProperties = TargetResources[0].modifiedProperties
| order by TimeGenerated desc
```

> **Note:** Using `has "Certificates and secrets management"` avoids a known Microsoft Entra ID quirk where the exact `OperationName` string can include a trailing space.

### Option B: Daily Read-Only PowerShell Report

If you do not yet stream audit logs to Log Analytics or Sentinel, schedule this read-only script to run every 24 hours and report every newly added secret or certificate—showing **who** added it, **which** app was modified, and whether it was a **secret** or a **certificate**:

👉 <a href="https://github.com/AzureBrother/AzureBrother.github.io/blob/main/scripts/Get-NewAppCredentials.ps1" target="_blank" rel="noopener noreferrer">Get-NewAppCredentials.ps1</a>

**Prerequisites:**
- Module: `Microsoft.Graph.Authentication`
- Delegated scope: `AuditLog.Read.All` plus a role such as **Reports Reader** or **Security Reader**.
- Retention: 7 days (Entra Free) or 30 days (Entra ID P1/P2).

```powershell
# Check the last 24 hours (default)
.\Get-NewAppCredentials.ps1

# Check the last 7 days (168 hours)
.\Get-NewAppCredentials.ps1 -Hours 168 -OutputFolder "C:\temp"
```

### Triage Rules: New Credential—Now What?

Alert on **every** new credential, and tailor your response based on context:

| Signal | Response |
|---|---|
| Added by an **app**, not a person | **Investigate immediately** |
| Added to a **service principal** or an app with **mail / high permissions** | **Investigate immediately** |
| **Secret** added to an app that should use only certificates or federation | **Investigate immediately** |
| **Planned rotation** by a known owner with a verified change ticket (and none of the 3 rules above match) | **Record and close** |

---

## Step 3: Block New Password Additions with Entra Application Policies

In the **Microsoft Entra admin center**, navigate to:

> **Entra ID → Enterprise applications → Application policies → Block password addition**

Enabling this policy enforces both `passwordAddition` and `symmetricKeyAddition` restrictions across applications and service principals:

1. Set **Status** to **On**.
2. Set **Applies to** to **All applications** (or **All applications with exclusions** if specific legacy apps temporarily require secrets).
3. Review **service principal credential restrictions** as well so attackers cannot bypass App Registration controls by adding credentials directly to a Service Principal.

> **Important:** Blocking password addition stops *new* secrets from being created. Existing secrets keep working until they expire or you remove them—so pair this policy with your Step 1 inventory cleanup. *(Custom per-application management policies require Microsoft Entra Workload ID licensing.)*

---

## Step 4: Scope Mail Access with RBAC for Applications in Exchange Online

By default, granting Microsoft Graph `Mail.Read` or `Mail.Send` (Application) in Entra ID gives the application access to **every mailbox in the tenant**.

Instead, use **RBAC for Applications in Exchange Online** to scope the app to a single approved mailbox (or a tight Management Scope / Administrative Unit):

1. Register the Entra Service Principal inside Exchange Online (`New-ServicePrincipal`)—using the **Enterprise Application (Service Principal) Object ID**, *not* the App Registration Object ID.
2. Create a `New-ManagementScope` targeting only the approved mailbox using `UserPrincipalName` (`PrimarySmtpAddress` is not a supported filter property for Management Scopes).
3. Assign `Application Mail.Read` or `Application Mail.Send` scoped to that Management Scope via `New-ManagementRoleAssignment`.
4. Verify with `Test-ServicePrincipalAuthorization`, wait **15–60 minutes (up to 2 hours)** for Exchange Online replication, test the app, and **then remove the tenant-wide Microsoft Graph `Mail.Read` / `Mail.Send` permission from Entra ID**.

> **Critical:** Exchange Online RBAC for Applications is **additive** with Entra ID Graph permissions. If you leave the tenant-wide Graph `Mail.Read` or `Mail.Send` grant in place, the application can still reach every mailbox in your tenant.

### Download & Run

Download the sanitized scripts from this repository:
- **Scoped Mail Read (`Application Mail.Read`):** 👉 <a href="https://github.com/AzureBrother/AzureBrother.github.io/blob/main/scripts/Grant-AppPermissionToReadEmails.ps1" target="_blank" rel="noopener noreferrer">Grant-AppPermissionToReadEmails.ps1</a>
- **Scoped Mail Send (`Application Mail.Send`):** 👉 <a href="https://github.com/AzureBrother/AzureBrother.github.io/blob/main/scripts/Grant-AppPermissionToSendEmails.ps1" target="_blank" rel="noopener noreferrer">Grant-AppPermissionToSendEmails.ps1</a>

**Prerequisites:**
- Module: `ExchangeOnlineManagement` (`Install-Module ExchangeOnlineManagement -Force`)
- Role: **Exchange Administrator** or **Global Administrator**

```powershell
# Scope Mail.Read to a single mailbox
.\Grant-AppPermissionToReadEmails.ps1 `
    -TargetMailbox "invoices@contoso.com" `
    -AppClientId "00000000-0000-0000-0000-000000000000" `
    -AppObjectId "11111111-1111-1111-1111-111111111111" `
    -DisplayName "Scoped Mail Reader App"

# Scope Mail.Send to a single mailbox
.\Grant-AppPermissionToSendEmails.ps1 `
    -TargetMailbox "notifications@contoso.com" `
    -AppClientId "00000000-0000-0000-0000-000000000000" `
    -AppObjectId "11111111-1111-1111-1111-111111111111" `
    -DisplayName "Scoped Mail Sender App"
```

---

## Lab Demo Script (Safe Single-Mailbox Proof of Concept)

Want to reproduce the demo safely in a **lab tenant** to prove to stakeholders that a single client secret + `Mail.Read` can read a test mailbox with no user and no MFA?

👉 <a href="https://github.com/AzureBrother/AzureBrother.github.io/blob/main/scripts/Read-EmailSecrets.ps1" target="_blank" rel="noopener noreferrer">Read-EmailSecrets.ps1</a>

```powershell
.\Read-EmailSecrets.ps1 `
    -TenantId "contoso.com" `
    -AppId "00000000-0000-0000-0000-000000000000" `
    -Mailbox "labuser@contoso.com"
```

---

## Final Entra ID Admin Checklist

Always choose your workload identity credential in this order of preference: <br> 
**1. Managed Identity → 2. Workload Identity Federation → 3. Certificate → 4. Client Secret (exception only).**

- [ ] **Run the inventory** (`Get-AppSecretInventory.ps1`) and remediate apps with mail access + secrets + no owner first.
- [ ] **Assign two owners** to every critical application—and treat owners as privileged.
- [ ] **Turn on new-credential alerts** (KQL in Log Analytics/Sentinel, or daily `Get-NewAppCredentials.ps1`).
- [ ] **Block password addition** in Entra ID Application Policies (with named exclusions only), then remove existing secrets separately.
- [ ] **Scope mail permissions** with RBAC for Applications in Exchange Online and remove tenant-wide Graph `Mail.Read` / `Mail.Send`.
- [ ] **Rehearse incident response:** disable the Service Principal, remove unauthorized credentials/owners/grants, rotate reached secrets, and remember that standard non-CAE access tokens can remain valid for ~60–90 minutes. Where supported (single-tenant service principals calling Microsoft Graph with Entra Workload ID Premium), enable **Continuous Access Evaluation (CAE) for workload identities** with the `cp1` client capability.

---

<!-- TODO: Once the YouTube video is public, add the direct video link below -->
If you found this guide helpful, make sure to 👉 <a href="https://www.youtube.com/@Azure.Brother" target="_blank" rel="noopener noreferrer">Subscribe to Azure Brother on YouTube</a> for more Microsoft Entra ID and cloud security deep dives. Remember, when it comes to Azure, you always got your brother in the cloud! ☁️
