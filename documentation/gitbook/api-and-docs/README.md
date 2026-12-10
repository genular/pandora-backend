---
icon: code
description: "Create personal pdr_live_ API keys and explore PANDORA's role-filtered OpenAPI 3.0.3 specification across all services."
---

# API keys & OpenAPI reference

Navigate to **API & Docs** (`#/api/index`) from the left sidebar (or from the shortcuts inside [User settings](../general/user-account/user-settings.md#personal-api-keys--openapi-reference)) to automate uploads, dataset profiling, SIMON AutoML workflows, R Discovery/Exploration analytics, and queue monitoring across all three PANDORA services.

The top header bar surfaces:

* **Role scope pill:** Indicates whether you are viewing **`Global Administrator Scope`** (`account_type = 1`) or **`Standard User Scope`**.
* **Live OpenAPI 3.0.3 badge:** Shows the active operation count exposed to your role (**`137` endpoints** for Global Administrators; **`106` endpoints** for Standard Users).
* **Copyable service base URLs:**
  * **Backend (PHP Slim):** `https://pandora-backend.atomic-lab.org`
  * **R Plots (Plumber):** `https://pandora-plots.atomic-lab.org`
  * **R Analysis (Plumber):** `https://pandora-analysis.atomic-lab.org`
* **`Refresh` & `Download openapi.json`:** Reloads live server metadata or downloads the role-filtered OpenAPI 3.0.3 JSON document from `GET /backend/api/openapi.json` for client SDK generation or Postman/Insomnia import.

---

## Role-filtered OpenAPI 3.0.3 breakdown

`GET /backend/api/openapi.json` dynamically tailors the OpenAPI **3.0.3** (`info.version: 2.1.0`) catalog to the authenticated caller's role:

### Summary by service, method & access flag

| Dimension | Category | Global Admin | Standard User |
| :--- | :--- | :---: | :---: |
| **Total** | Unique paths / operations | **137** | **106** |
| **Service** | `backend` | 97 | 66 |
| **Service** | `plots` | 35 | 35 |
| **Service** | `analysis` | 5 | 5 |
| **HTTP method** | `GET` | 81 | 66 |
| **HTTP method** | `POST` | 55 | 39 |
| **HTTP method** | `DELETE` | 1 | 1 |
| **Access flag** | `admin_only` (`x-admin-only`) | 31 | 0 |
| **Access flag** | `session_only` (`x-session-only`) | 5 | 5 |
| **Access flag** | `public` | 10 | 9 |
| **Tags** | Distinct tag groups | 15 | 14 |

### Operation counts across all 15 OpenAPI tags

| Tag | Global Admin | Standard User |
| :--- | :---: | :---: |
| `AI Assistant` | 1 | 1 |
| `API Keys` | 5 | 5 |
| `Administration` | 31 | 0 |
| `Authentication & Account` | 10 | 10 |
| `CSV Intake Doctor` | 2 | 2 |
| `Dashboard` | 1 | 1 |
| `Discovery Plots (R)` | 15 | 15 |
| `Exploration Plots (R)` | 19 | 19 |
| `OpenAPI` | 1 | 1 |
| `Public Benchmark Datasets` | 4 | 4 |
| `Queues & Models` | 9 | 9 |
| `SIMON Predictive ML` | 11 | 11 |
| `Statistical Analysis (R)` | 5 | 5 |
| `System & Activity Logs` | 12 | 12 |
| `Workspace & Filesystem` | 11 | 11 |
| **Total** | **137** | **106** |

---

## Tab 1: `API Keys & Quick Start` (`?tab=keys`)

Manage personal **`pdr_live_`** API keys for scripts, CI pipelines, R notebooks, and Python workflows.

<figure><img src="../.gitbook/assets/api-keys-quickstart.png" alt="API Keys and Quick Start tab displaying masked pdr_live_ personal API keys, reveal and revoke actions, header switcher, and copyable code examples"><figcaption><p>The API Keys &amp; Quick Start tab (#/api/index?tab=keys) with up to 10 encrypted personal keys and multi-language starter snippets.</p></figcaption></figure>

### Key security model & lifecycle

* **Quota:** Up to **10 personal API keys** per account, each formatted with the `pdr_live_` prefix (displayed masked in the table, e.g., `pdr_live_demo••••••••9a4f`).
* **Cryptographic storage & re-reveal:** Keys are **hashed with `SHA-256`** for constant-time request verification and **encrypted at rest with `AES-256-GCM`**. Unlike the **one-time** 32-character personal password recovery key in [User settings](../general/user-account/user-settings.md#personal-recovery-key), an existing API key **can be re-revealed at any time during an authenticated browser session** — clicking **Reveal** decrypts it briefly and **auto-hides after 60 seconds**.
* **Role inheritance (no per-key scopes):** Every API key inherits the caller's exact account role and permissions (`Standard User` or `Global Administrator`).
* **Session-only key management:** All 5 key-management routes (`/backend/user/api-keys*`) are strictly **`session_only`** — an API key **cannot** create, list, reveal, or revoke API keys.
* **Admin encryption warning:** If a deployment falls back to the default `PANDORA_APP_KEY` secret (`default.secret`), Global Administrators see a warning banner recommending a unique deployment encryption key.
* **Creating a key:** Click create, enter a descriptive label (for example, `pipeline-sync`), and select an expiration preset: **`Never expires`**, **`30 days`**, **`90 days`**, **`180 days`**, **`1 year (365 days)`**, or **`Custom date…`**.
* **Tracking & actions:** The responsive key table (switching to cards on mobile) reports **Name**, masked key preview (`pdr_live_demo••••••••9a4f`), **Status**, **Created**, **Last Used** (with client IP such as `198.51.100.12`), and **Expires**, alongside **`Reveal` / `Hide`** (60 s TTL), **`Copy`**, and **`Delete`** controls.

### Supported authentication headers

Pass your personal API key across Backend, R Plots, and R Analysis endpoints using **any one** of these three HTTP request headers:

| Header | Example value | Accepted? |
| :--- | :--- | :---: |
| `Authorization` | `Bearer YOUR_PANDORA_API_KEY` | Yes |
| `X-API-Key` | `YOUR_PANDORA_API_KEY` | Yes |
| `X-TOKEN` | `YOUR_PANDORA_API_KEY` | Yes |
| URL query parameters | `?api_key=…` or `?token=…` | **No — explicitly rejected** |

{% hint style="warning" %}
Never pass API keys inside URL query strings (they are rejected by the server to keep secrets out of proxy and browser access logs), and never commit plaintext `pdr_live_` credentials into version control. Load them from an environment variable such as `PANDORA_API_KEY`.
{% endhint %}

### Base64-encoded `submitData` helper

Several legacy and R Plumber endpoints expect structured parameters packed inside a **Base64-encoded JSON** `submitData` field. The Quick Start card includes a toggleable **Base64 JSON payload encoder** helper so you can craft and copy valid encoded strings interactively before sending them from scripts.

### Quick-start code examples

Use the header switcher (`Bearer` | `X-API-Key` | `X-TOKEN`) and optional `Insert revealed key` toggle directly inside the UI, or start from these templates (replacing `YOUR_PANDORA_API_KEY` with a key from your account):

{% tabs %}
{% tab title="cURL" %}
```bash
# Download the role-filtered OpenAPI 3.0.3 schema (Bearer header)
curl -sS \
  -H "Authorization: Bearer YOUR_PANDORA_API_KEY" \
  "https://pandora-backend.atomic-lab.org/backend/api/openapi.json" \
  -o openapi.json

# Alternative X-API-Key header against live queue telemetry
curl -sS \
  -H "X-API-Key: YOUR_PANDORA_API_KEY" \
  "https://pandora-backend.atomic-lab.org/backend/queue/42/telemetry"
```
{% endtab %}

{% tab title="Python (requests)" %}
```python
import base64
import json
import os
import requests

BASE_BACKEND = "https://pandora-backend.atomic-lab.org"
API_KEY = os.environ.get("PANDORA_API_KEY", "YOUR_PANDORA_API_KEY")

headers = {
    "Authorization": f"Bearer {API_KEY}",
    "Accept": "application/json",
}

# Inspect live role-filtered OpenAPI metadata
spec = requests.get(f"{BASE_BACKEND}/backend/api/openapi.json", headers=headers, timeout=30).json()
print(spec["info"]["version"], len(spec["paths"]))

# Helper for endpoints that accept Base64-encoded JSON `submitData`
def encode_submit_data(payload: dict) -> str:
    raw = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    return base64.b64encode(raw).decode("ascii")
```
{% endtab %}

{% tab title="R (httr2)" %}
```r
library(httr2)
library(jsonlite)

base_backend <- "https://pandora-backend.atomic-lab.org"
api_key <- Sys.getenv("PANDORA_API_KEY", unset = "YOUR_PANDORA_API_KEY")

resp <- request(paste0(base_backend, "/backend/api/openapi.json")) |>
  req_headers(`X-API-Key` = api_key, Accept = "application/json") |>
  req_perform()

spec <- resp_body_json(resp)
message("OpenAPI paths visible to caller: ", length(spec[["paths"]]))

# Encode a named list for `submitData` Base64 JSON parameters
encode_submit_data <- function(x) {
  base64_enc(charToRaw(toJSON(x, auto_unbox = TRUE)))
}
```
{% endtab %}
{% endtabs %}

---

## Tab 2: `OpenAPI Reference` (`?tab=reference`)

Browse, search, and interactively test every route permitted for your account directly inside the built-in OpenAPI explorer.

<figure><img src="../.gitbook/assets/api-openapi-reference.png" alt="OpenAPI Reference explorer tab with credential picker, header switcher, service radio pills, HTTP method filter, tag chips, expandable operation schema, Copy cURL, and Execute button"><figcaption><p>The interactive OpenAPI 3.0.3 Reference explorer (#/api/index?tab=reference) supporting live try-it-out calls and masked cURL generation.</p></figcaption></figure>

* **Try-it-out credential picker:** Choose **`Current browser session`**, any active personal API key stored on your account, or **`Paste custom API key…`** (with visibility toggle).
* **Header format switcher:** Test endpoints using `Authorization: Bearer`, `X-API-Key`, or `X-TOKEN`.
* **Search & multi-facet filters:**
  * Live free-text filter across path, summary, description, and `operationId`.
  * Service filter pills: **`All`**, **`Backend`**, **`Plots`**, and **`Analysis`**.
  * HTTP method dropdown: **`All methods`**, **`GET`**, **`POST`**, and **`DELETE`**.
  * Scrollable **tag chip bar** (**15** tags for Global Admin; **14** tags for Standard User).
  * **`Expand all` / `Collapse all`** controls for rapid scanning.
* **Expandable operation cards:** Show the HTTP method badge, route path, summary, access & runtime pills (**`Admin only`**, **`Session only`**, **`Public`**, **`R Plots`**, **`R Analysis`**, **`Base64`**), target server URL, `operationId`, parameter specifications, example Base64 JSON payloads, and request body schema table.
* **Masked `Copy cURL` & live `Execute`:** Copy a ready-to-run shell snippet with your API secret left masked, or press **`Execute`** to send the request live and inspect HTTP status, headers, and formatted response body.

{% hint style="note" %}
For **multipart binary file uploads** (such as uploading a dataset directly to `/backend/system/filesystem/upload`), use `curl -F` from the command line — or upload interactively through [Workspace](../general/workspace.md) — rather than the JSON try-it-out panel:

```bash
curl -sS -X POST \
  -H "Authorization: Bearer YOUR_PANDORA_API_KEY" \
  -F "file=@cohort.csv" \
  "https://pandora-backend.atomic-lab.org/backend/system/filesystem/upload"
```
{% endhint %}
