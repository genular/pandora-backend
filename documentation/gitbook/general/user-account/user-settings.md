---
icon: gear
description: "Update profile details, select an AI Assistant provider, rotate your personal recovery key, and export diagnostic logs."
---

# User settings

Open **Settings** (`#/settings/index`) from the top-right user profile menu, the **UpdateWatcher** popover, or the `Ctrl+K` / `⌘K` Command Palette. Passing `?startIndex=0`, `1`, or `2` highlights the Profile, Debugging/Administration, or Danger area card respectively.

<figure><img src="../../.gitbook/assets/settings-profile-ai.png" alt="PANDORA User Settings page displaying the avatar summary card, profile fields, AI Assistant provider toggle, and personal recovery key controls"><figcaption><p>The card-based User Settings page (#/settings/index) covering profile details, AI provider selection, and recovery key rotation.</p></figcaption></figure>

## Avatar & profile summary

At the top of the page, the summary card renders your account avatar (`/backend/user/avatar?id=<uid>&size=256`), username (`dr.alex`), and email address (`alex.researcher@example.org`).

## Account & profile information

* **Read-only identifiers:** **Username** and **Email address** are locked after account creation to preserve audit-trail and queue-ownership integrity.
* **Editable fields:** Update your **First name**, **Last name**, and optional **Phone** number, then click **Save** at the bottom of the card. *(Saving changes is disabled on public demo servers.)*

## AI Assistant & Interpretation

Choose which inference provider powers the docked [AI Assistant](../ai-assistant-and-console.md). Settings apply per account and can be updated at any time:

{% tabs %}
{% tab title="Local agy-api (Host)" %}
Uses the optional host-local `agy-api` daemon configured strictly server-side on loopback (`http://127.0.0.1:8787`), running in a **Read-only sandbox** without requiring a personal third-party API key.

* Displays a live **online / offline** status badge, daemon **uptime**, and **available model count**.
* Click **Refresh** to re-probe host availability and reload the model dropdown.
* If the local daemon is stopped, PANDORA displays a hint to start it on the host (`sudo systemctl start agy-api`) along with a one-click **Switch to External API** fallback alert.
{% endtab %}

{% tab title="External API" %}
Connects to any **OpenAI-compatible HTTPS endpoint** using your own credentials:

* **API endpoint (`llm_api_endpoint`):** Enter the HTTPS base URL for your provider.
* **Personal API key (`llm_api_key`):** Entered via a masked password input and stored **encrypted at rest** on the backend. Check **Remove saved API key** and click **Save** to clear a stored credential.
* **Model selector:** Pick from preset models or type any custom model identifier directly (`allow-create` filterable dropdown).
{% endtab %}
{% endtabs %}

Click **Save** to persist provider, endpoint, credential, and default model selections, or click **Open AI Assistant** to jump directly into the docked chat drawer. You can also override the active model per conversation from inside the Assistant header.

## Personal recovery key

The **Registration key** / **Personal recovery key** row always displays **`Configured (hidden for security)`** — the existing key is never echoed back to the browser.

1. Click **Rotate** to invalidate your previous key and generate a fresh **32-character personal recovery key**.
2. Copy the new key immediately from the one-time **Save Your New Recovery Key** modal and store it in your password manager.

Use this key whenever you need to change or recover your password offline on the [Reset password](reset-password.md) screen.

## Personal API Keys & OpenAPI Reference

Two quick-launch buttons route directly to PANDORA's programmatic access hub ([API & Docs](../../api-and-docs/README.md)):

* **Manage API Keys** → `#/api/index?tab=keys` (create, reveal, copy, or delete up to 10 personal `pdr_live_` keys).
* **OpenAPI Docs** → `#/api/index?tab=reference` (browse and execute live OpenAPI 3.0.3 endpoints filtered to your account role).

## Platform Administration & Debugging

The contents of this card depend on your account role (all update and download controls are disabled on public demo servers):

* **Global Administrators (`account_type = 1`):**
  * **Open Administration Center** — Navigates to [`#/admin/index`](../../administration/README.md).
  * **Update** — Initiates a platform update check/run.
  * **System log file** — Downloads archived backend, cron, and R worker logs (`.tar.gz`).
  * **Browser log file** — Exports client-side actions and captured console events from the current session.
* **Standard Users:** Displays the **Client Diagnostics** card with **Browser log file** (`Export browser log`) so you can attach sanitized frontend diagnostics when reporting an issue.

## Danger area

Click **Delete your account** to permanently delete your user record and associated workspace artifacts (disabled on public demo servers).

{% hint style="danger" %}
Account deletion is permanent and cannot be undone. Export any trained models, raw CSV files, and [Publication Figure Pack](../figure-pack.md) `.zip` bundles beforehand.
{% endhint %}

## Version footer & items located elsewhere

The footer prints `PANDORA 2.1.0 (<env>) · aTomic Lab`. Several controls live outside Settings by design:

* **Password change / reset:** Perform offline at [Reset password](reset-password.md) (`#/authenticate?action=reset`).
* **Active session inspection & revocation:** Resetting your password revokes all of your sessions immediately; Global Administrators can also inspect and revoke individual or all active sessions for any user inside the [Administration Center → Users & Invites (`Dossier` drawer)](../../administration/README.md).
* **Interface language:** Switch between 25 locales from the globe icon in the [top navigation bar](../navigation-and-interface.md#top-navigation-bar).
* **Backend server URLs:** Auto-discovered on startup from the deployment configuration (no interactive URL editor).
