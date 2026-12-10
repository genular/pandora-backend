---
icon: user-plus
description: "Sign in to PANDORA or register a personal account using the 2-step wizard and save your 32-character recovery key."
---

# Account creation

All authentication workflows live on the unified **`#/authenticate`** page, which includes the navbar locale picker (25 languages) and a keyboard-accessible three-tab switcher: **Sign In**, **Create Account**, and **Reset Password**. Press `Esc` from **Create Account** or **Reset Password** to return to **Sign In**.

{% hint style="info" %}
On local Docker deployments launched with the default compose ports, open `http://localhost:3010` (first boot may take up to 1 minute while MariaDB and the R Plumber worker pool initialize). Hosted instances are served at a domain such as `https://pandora.atomic-lab.org`.
{% endhint %}

## Automatic backend configuration

There is no manual server-URL form on the sign-in screen. On initial page load (when the browser session is not yet initialized), PANDORA automatically connects to the configured endpoint defined in frontend config (`$config.server.backend`, for example `https://pandora-backend.atomic-lab.org`) to discover backend, plots, and analysis service addresses.

If the backend is still booting or unreachable, a blocking modal appears with a **Retry** button and a link back to the homepage.

## Sign In

Open **`#/authenticate?action=login`** (the default landing route for signed-out visitors) to sign in with either your **username** (for example, `dr.alex`) or **email address** (for example, `alex.researcher@example.org`) and password.

<figure><img src="../../.gitbook/assets/auth-sign-in.png" alt="PANDORA Sign In screen with username or email field, password peek button, and three-tab authentication switcher"><figcaption><p>The Sign In tab on #/authenticate with hardened lockout, Caps Lock detection, and adaptive CAPTCHA support.</p></figcaption></figure>

Built-in sign-in safeguards and conveniences include:

* **Password visibility toggle (`Alt+Shift+P`):** Click the eye icon or press `Alt+Shift+P` (macOS: `⌥⇧P`) to reveal or mask your password.
* **Caps Lock indicator:** Displays an inline warning pill inside the password field whenever Caps Lock is active while typing.
* **Remaining-attempts warning:** When failed attempts leave 3 or fewer tries before throttling, PANDORA displays the exact remaining count.
* **Cooldown lockout timer:** Repeated failures trigger a temporary rate-limit lockout accompanied by a live countdown timer.
* **Adaptive CAPTCHA:** If risk or failure thresholds are crossed, an inline CAPTCHA challenge is presented automatically before submitting credentials.
* **Safe post-login redirect:** Signing in returns you either to the validated internal route in the `redirect` query parameter or to [Dashboard](../dashboard.md).
* **Demo server mode:** When an instance runs in public demo mode, the **Create Account** and **Reset Password** tabs are disabled with an informational banner, and demo credentials are pre-filled automatically.

## Create Account (2-step private registration wizard)

Click **Create Account** (or visit **`#/authenticate?action=register`**) to register a personal researcher account.

{% hint style="info" %}
PANDORA v2.1.0 exposes only the **private personal account** registration flow. Organization self-registration is intentionally hidden until implemented.
{% endhint %}

### Step 1: Create personal account

Complete the registration form with live inline validation:

| Field | Requirement | Notes |
| :--- | :--- | :--- |
| **Username** | 3–32 characters, unique | Checked asynchronously against the backend as you type (for example, `dr.alex`). Cannot be changed after signup. |
| **Institutional email** | Valid, unique email address | Checked live for format and availability (for example, `alex.researcher@example.org`). Cannot be changed after signup. |
| **Password & confirm password** | Strong password meeting strength policy | Monitored by a live **4-segment password strength meter** checking `8+ chars`, lowercase letter, uppercase letter, number, and symbol. Includes the Caps Lock badge and `Alt+Shift+P` visibility toggle. |
| **First name & last name** | Required display names | Editable later inside [User settings](user-settings.md). |
| **Phone number** | Optional | Contact field; editable later inside [User settings](user-settings.md). |
| **Invite / registration key** | Governed by instance policy | Validated live before submission. Obtain an invite code from your instance administrator (or leave blank only when **Open Public Registration** is enabled in the [Administration Center](../../administration/README.md)). |
| **CAPTCHA** | Conditional | Shown automatically if adaptive anti-abuse checks are triggered. |

<figure><img src="../../.gitbook/assets/auth-register-step1.png" alt="Step 1 of the PANDORA private account registration wizard with live availability validation, password strength meter, and invite key input"><figcaption><p>Step 1 of the private registration wizard showing live field checks and the 4-segment password strength meter.</p></figcaption></figure>

### Step 2: Welcome & one-time 32-character recovery key

Upon successful registration, Step 2 displays a welcome banner containing your newly issued **32-character personal password recovery key**, along with a one-click copy button and a button to proceed to Sign In.

{% hint style="warning" %}
**Save your 32-character personal recovery key immediately in a password manager.** It is displayed **only once** at signup and is required for offline self-service password resets. If you lose it, a Global Administrator must reset your password manually — or you can generate a replacement later while signed in via [User settings → Personal recovery key](user-settings.md#personal-recovery-key).
{% endhint %}

## First-user Global Admin bootstrap

On a brand-new PANDORA deployment with zero existing user rows, the **first account registered** through `POST /backend/user/register` is automatically bootstrapped with **Global Administrator** privileges (`account_type = 1`). All subsequent self-registered accounts receive standard user permissions unless promoted in [Administration Center → Users & Invites](../../administration/README.md).

## Email verification

Email verification is exposed strictly as a **backend-only endpoint** (`GET /backend/user/verify/{hash}`), rate-limited to **20 requests per 900 seconds per IP address**. There is no standalone frontend verification page; instances that do not configure outbound SMTP rely directly on administrator invite codes and the offline 32-character personal recovery key.

## Next steps

* [Reset password](reset-password.md) — Recover access using your email and 32-character personal recovery key.
* [User settings](user-settings.md) — Configure the AI Assistant provider, update profile details, or rotate your recovery key.
* [Navigation & interface](../navigation-and-interface.md) — Tour the dashboard shell, Command Palette, and Guided Workflow Stepper.
