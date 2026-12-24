# Your Admin MFA Isn't Enough: Locking Down Microsoft Entra ID Admins

Standard MFA - including Microsoft Authenticator push notifications - is no longer enough to protect your privileged Microsoft Entra ID accounts.

With AI-driven phishing and Adversary-in-the-Middle (AiTM) relay pages, an attacker can craft a hyper-personalized lure, sit transparently between your admin and Microsoft's real sign-in page, let the admin complete MFA normally, and walk away with the **session token** - without ever needing the password.

In my previous [Conditional Access Policies Blueprint](./entra-id-ca-blueprint.md), **CA10** required admins to satisfy *either* phishing-resistant MFA *or* a compliant device. Today, **either/or is no longer enough**. Your cloud admins need **both**.

If you prefer a visual walkthrough, watch the full 6-minute demo on the **Azure Brother** YouTube channel:

[![Watch the video](https://img.youtube.com/vi/2yfH2J6Zk4E/maxresdefault.jpg)](https://youtu.be/2yfH2J6Zk4E)

---

## Why Standard Admin MFA Fails Against AiTM Phishing

Here is how a modern session-hijacking attack unfolds against a privileged account:

1. **AI-Powered Lure:** An attacker researches a specific admin using public signals (LinkedIn, job postings, GitHub) and sends a convincing, role-specific message (e.g., an urgent PIM approval or access review).
2. **Real Sign-In Through a Relay:** The admin clicks the link, enters credentials on a reverse-proxy relay page that looks identical to `login.microsoftonline.com`, and approves MFA on their phone.
3. **Token Theft:** Microsoft Entra ID issues a valid session cookie/token. The relay captures it and hands it straight to the attacker.
4. **Full Tenant Exposure:** Replaying that single session token from the attacker's own machine exposes mailboxes, Intune devices, Azure subscriptions, users, enterprise apps, and security settings.

**Why Passkeys + Compliant Devices Break the Chain:**
* **Phishing-Resistant MFA (FIDO2 Passkeys)** uses origin-bound cryptography. The hardware key refuses to sign for the attacker's fake relay domain, stopping AiTM phishing before a token is ever minted.
* **Intune Compliant Device** ensures that even if a session is targeted from an unmanaged machine, access is denied unless the endpoint is Entra-joined and meets your compliance policies.

---

## The #1 Conditional Access Mistake Exposing Admins

When reviewing Entra ID tenants, the most common mistake I see on admin policies is under **Target resources**.

Instead of selecting **All resources (formerly 'All cloud apps')**, many teams select **Specific resources → Microsoft Admin Portals**.

That leaves a massive blind spot. Targeting only the admin portals misses:
* **Microsoft Graph**
* **PowerShell / Microsoft Graph PowerShell**
* **Azure CLI**
* **Azure PowerShell**

An attacker doesn't need the web portal to compromise your tenant-scripting against Graph or Azure CLI is faster and quieter. **Always scope your admin Conditional Access policy to `All resources`.**

---

## Step 1: Configure Attested Hardware Passkey Profiles

Before enforcing phishing-resistant MFA on your admins, configure **Passkey (FIDO2) Profiles** so admins can only register attested hardware security keys:

1. In the **Microsoft Entra admin center**, navigate to **Protection → Authentication methods → Policies → Passkey (FIDO2)**.
2. Open the **Configure** tab and review or create a dedicated profile (e.g., `Security Keys`):
   * **Enforce attestation:** `Yes`
   * **Passkey types:** `Device-bound` (hardware security keys such as YubiKey)
   * **Key restrictions:** Optionally restrict to approved AAGUIDs for your organization's hardware keys.
3. Switch to the **Enable and target** tab, add your cloud admin security group (e.g., `sg-cloud admins`), and assign the `Security Keys` profile.
4. Click **Save**.

> **Note:** Passkey Profiles control *what admins can register*. If you also want to restrict *sign-in* exclusively to hardware FIDO2 keys (excluding Windows Hello for Business or Certificate-Based Auth), create a **Custom Authentication Strength** in Entra ID that allows only FIDO2 security keys.

---

## Step 2: Upgrade CA10 to Require ALL Controls

Now update your admin Conditional Access policy (**CA10**) from *"either/or"* to **both**:

1. Navigate to **Protection → Conditional Access → Policies** and open **CA10**.
2. Rename it clearly so the intent is obvious, e.g.:
   `CA10 - Admins - All Apps - Require Compliant device AND Phishing-resistant MFA`
3. Verify **Assignments**:
   * **Users / Roles:** Include your privileged directory roles (or admin security group) and **exclude your two Break-Glass accounts**.
   * **Target resources:** **All resources (formerly 'All cloud apps')**.
4. Open **Access controls → Grant**:
   * Check **Require authentication strength** → `Phishing-resistant MFA` (or your custom FIDO2-only strength).
   * Check **Require device to be marked as compliant**.
   * Under **For multiple controls**, select **Require all the selected controls**.
5. Acknowledge the lockout warning and click **Save**.

> **Bootstrap Tip:** Because `All resources` covers `mysignins.microsoft.com`, admins who don't yet have a passkey registered won't be able to sign in to register one once enforced. Issue a time-limited **Temporary Access Pass (TAP)**—or register keys during your pilot phase-before flipping the policy from Report-only to On.

---

## Handling External Consultants Without Breaking Security

What if you work with external consultants who don't have an Intune-compliant corporate device?

* **Best option:** Provision them a **Windows 365 Cloud PC**, Azure Virtual Desktop (AVD), or Privileged Access Workstation (PAW) so they sign in from a compliant device.
* **Exception pattern (if a Trusted Location is required):** Avoid adding a Trusted Location exclusion directly onto your main **CA10** policy, as excluding a network there would also bypass phishing-resistant MFA for *all* admins signing in from that IP range. Instead, scope consultants to a **separate Conditional Access policy** that still enforces **Phishing-Resistant MFA** alongside Trusted Locations and tight session controls.

---

## The 7-Point Entra ID Admin Hardening Checklist

Before flipping enforcement to **On** for all admins, make sure these seven guardrails are in place:

1. **Two Break-Glass Accounts:** Cloud-only Global Admins excluded from every Conditional Access policy, protected with offline FIDO2 security keys, and monitored with an alert on the very first sign-in.
2. **Dedicated Cloud-Only Admin Accounts:** Admins must use a dedicated cloud-only account (no mailbox, not synced from on-premises AD) for privileged work - never their daily email/browsing account.
3. **Eligible PIM Roles Only:** Never assign privileged roles permanently. Make roles **Eligible** in Privileged Identity Management (PIM) with time-bound activation and require **phishing-resistant MFA** on activation.
4. **Token Protection & Continuous Access Evaluation (CAE):** Enable **Token Protection** where supported to bind tokens to the device, and leverage **CAE** so active sessions are revoked near real time when risk changes.
5. **High-Signal Security Alerts:** Alert your security team via Microsoft Sentinel or Log Analytics on **CA policy changes**, **break-glass sign-ins**, **new passkey registrations**, and **privileged role activations**.
6. **Safe, Phased Rollout:** Start in **Report-only mode**, test with a **pilot group** (e.g., 3 admins), publish a clear **how-to guide** for admins, and keep a documented **rollback plan**.
7. **Two Passkeys & Strict Recovery:** Require **two device-bound passkeys** per admin (primary + backup). If an MFA reset is ever needed, verify the admin's identity over a **live video call** before issuing a **Temporary Access Pass (TAP)**.

---

### 🚀 Ready to Lock Down Your Admins?

Watch the full step-by-step configuration and live YubiKey test here: [Your Admin MFA Isn't Enough! Lock Down Entra ID Admins Like This](https://youtu.be/2yfH2J6Zk4E).

If you found this guide helpful, make sure to 👉 <a href="https://www.youtube.com/@Azure.Brother" target="_blank" rel="noopener noreferrer">Subscribe to Azure Brother on YouTube</a> for more cloud security and architecture deep dives. Remember, when it comes to Azure, you always got your brother in the cloud! ☁️
