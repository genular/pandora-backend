---
icon: key
description: "Reset a forgotten PANDORA password offline using your account email address and personal recovery key."
---

# Reset password

PANDORA uses an **offline self-service password reset flow** so air-gapped laboratory servers and self-hosted Docker instances do not depend on outbound SMTP email links.

<figure><img src="../../.gitbook/assets/auth-reset-password.png" alt="PANDORA Reset Password form requesting email address, new password with confirmation, and personal recovery key"><figcaption><p>Offline password recovery at #/authenticate?action=reset using your personal recovery key.</p></figcaption></figure>

## How to reset your password

1. On the sign-in screen, select the **Reset Password** tab — or navigate directly to **`#/authenticate?action=reset`**. *(On public demo servers, this tab is disabled.)*
2. Enter your registered **account email address** (for example, `alex.researcher@example.org`).
3. Enter and confirm your **new password**. The live **4-segment password strength meter** scores length (`8+ chars`), lowercase, uppercase, numeric, and symbol coverage, and warns you if **Caps Lock** is enabled.
4. Paste your **personal recovery key** (minimum **16 characters**; enter the full **32-character hex key** issued on Step 2 of [account registration](account-creation.md#step-2-welcome--one-time-32-character-recovery-key) or most recently rotated in [User settings](user-settings.md#personal-recovery-key)).
5. Complete the **adaptive CAPTCHA** if challenged (repeated failed attempts also enforce a temporary cooldown lockout countdown timer).
6. Submit the form. On success, PANDORA automatically redirects you to the **Sign In** tab so you can authenticate with your new password.

{% hint style="warning" %}
**Active sessions are revoked immediately.** Completing a password reset invalidates **every active browser and device session** associated with your account so lost or stolen sessions cannot remain signed in. If you also suspect a personal API key was exposed, revoke it separately inside [API & Docs → API Keys & Quick Start](../../api-and-docs/README.md).
{% endhint %}

## Changing your password while signed in

[User settings](user-settings.md) does not include an inline "change password" form. To rotate your password intentionally:

1. Confirm you have your current **32-character personal recovery key** (if not, click **Rotate** in [User settings → Personal recovery key](user-settings.md#personal-recovery-key) and copy the new key first).
2. Sign out from the navbar user menu.
3. Complete the reset form at **`#/authenticate?action=reset`**.

## Lost recovery key?

Personal recovery keys are never stored in plaintext and cannot be emailed or displayed again after initial creation or rotation.

* Shared standard-user signup bypass keys (such as `atomiclab`, when enabled) **cannot** reset passwords.
* If you no longer have your recovery key, contact your instance's **Global Administrator** to issue a manual password reset from [Administration Center → Users & Invites](../../administration/README.md). Once you regain access, open [User settings](user-settings.md) and rotate your personal recovery key immediately.
