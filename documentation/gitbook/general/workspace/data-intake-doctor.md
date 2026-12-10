---
icon: kit-medical
description: "Diagnose and repair Excel workbooks, delimiters, encodings, decimal commas, missing tokens, and censored assay readings."
---

# Data Intake & Format Doctor

Wet-lab spreadsheets and instrument exports frequently fail strict CSV parsers due to semicolon or tab delimiters, UTF-8 byte-order marks, European decimal commas (`5,2`), preamble title lines, Excel formula errors (`#DIV/0!`), disguised missing strings (`N/A`, `NaaN`, `nd`), or limit-of-detection qualifiers (`<LOD`, `<0.5`). The **Data Intake & Format Doctor** inspects files interactively, scores their PANDORA readiness from **0 to 100**, shows cell-level before/after diffs, and outputs a clean RFC 4180 UTF-8 CSV together with a downloadable cleaning audit report.

## Two ways to launch

1. **Pre-upload mode (`mode="upload"`):** Leave **`Inspect uploads`** toggled on inside [Workspace](../workspace.md) and drop any `.csv`, `.tsv`, `.txt`, `.xlsx`, or `.xls` file onto the Dropzone — or click **`Inspect & Fix in Data Doctor`** on the alert banner whenever a raw upload is rejected by backend validation.
2. **Existing Workspace file mode (`mode="existing"`):** Select any tabular file already in [Workspace](../workspace.md) and click **`Clean & Fix`** (or launch it from the `Health & Profile` preview tab). Cleaning is strictly **non-destructive**: it writes a new cleaned CSV copy beside the original file and also provides a **`Re-scan on server`** trigger. *(Disabled on public demo servers.)*

{% hint style="info" %}
**Large-file streaming path (> 25 MB):** Files up to **25 MB** are diagnosed and cleaned directly in the browser (Excel parsing is lazy-loaded on demand). For files larger than **25 MB**, the dialog previews the leading **4 MB** sample (up to 5,000 rows) in the UI and executes the full memory-bounded streaming transformation server-side via `CsvDoctorService`.
{% endhint %}

## Readiness hero strip & parsing controls

The header bar shows compact format pills (detected file format and delimiter, line ending convention such as `CRLF` / `LF` / `CR`, and raw byte size), followed by the readiness hero strip:

* **Animated `0–100` readiness score ring:** Displays **`before → after`** improvement in real time as you toggle fixes (for example, `35 → 92 (+57)`).
* **4 summary KPI cards:**
  * **`Dimensions`** — Row × column count before and after drops or transposition.
  * **`Missing Tokens → NA`** — Count of Excel errors, disguised missing tokens, infinities, custom tokens, and sentinels standardized to `NA`.
  * **`Numeric Rescues`** — Count of localized/formatted cells converted into clean numeric readings (decimal commas, thousands separators, optional units).
  * **`Issues`** — Active count of blocking errors, safe fixes, optional fixes, and advisories.

<figure><img src="../../.gitbook/assets/workspace-intake-doctor-issues.png" alt="Data Intake and Format Doctor Issues and Fixes tab showing the readiness score ring, four KPI cards, parsing toolbar, and auto versus toggleable repair cards"><figcaption><p>The Data Intake &amp; Format Doctor Issues &amp; Fixes tab showing the animated 0–100 readiness ring, KPI summary strip, parsing controls, and categorized repair cards.</p></figcaption></figure>

Directly underneath the hero strip, an interactive **parsing toolbar** lets you override auto-detection at any time:

* **`Sheet` picker** (shown for `.xlsx` / `.xls` workbooks): Choose which worksheet to convert to UTF-8 CSV.
* **`Delimiter`:** `Auto` plus **4 explicit delimiters** — Comma (`,`), Semicolon (`;`), Tab (`\t`), and Pipe (`|`).
* **`Skip top rows` (`0–50`):** Skips instrument banners, `#` comment headers, or Excel `sep=` directives above the real column-header row (displays an `auto` tag when inferred automatically).
* **`Custom NA tokens`:** Comma-separated extra strings to treat as missing values (`NA`).
* **`Censored (<x, <LOD)` policy:** Three explicit statistical strategies for limit-of-detection readings (`<x`, `<=x`, `>x`, `>=x`, `<LOD`, `<LOQ`, `<LLOQ`, `BDL`, `BLQ`, `>ULOQ`, `>=ULOQ`, and context-sensitive `undetected`):
  * **`Keep as-is`** (`keep`, default) — Leaves original tokens untouched.
  * **`Convert to NA`** (`na`) — Replaces censored readings with `NA` for downstream imputation.
  * **`Half-LOD (<x → x/2)`** (`half_lod`) — Replaces numeric left-censored bounds (`<x` / `<=x`) with half the reported detection threshold (`x / 2`).

## The 3 diagnostic tabs

### 1. `Issues & Fixes`

Groups findings by safety level into **Blocking Errors**, **Safe Fixes** (always-applied **`Auto`** structural repairs plus default-on toggle switches), **Optional Fixes** (default-off transformations whose statistical implications warrant review, such as censored handling, unit stripping, mixed-type coercion, and suspected sentinel codes `-99`, `-999`, `-999.9`, `-9999`, `9999`, `99999`), and read-only **Advisories**. Expand any card to inspect up to 5 concrete row/column examples, a plain-language reason why the issue breaks R or ML pipelines, and a recommendation.

### 2. `Before → After Preview`

Displays up to 50 rows × 40 columns with side-by-side inline cell diffs highlighting every pending transformation — for example, `5,2 → 5.2`, `N/A → NA`, trimmed invisible whitespace, and deduplicated column header suffixes. Enable **`Show changed rows only`** to focus strictly on modified records.

<figure><img src="../../.gitbook/assets/workspace-intake-doctor-preview.png" alt="Before to After Preview tab inside Data Intake and Format Doctor with Show changed rows only enabled and inline cell diffs for decimal commas and standardized NA values"><figcaption><p>Inline cell-level diff inspection in the Before → After Preview tab with Show changed rows only enabled.</p></figcaption></figure>

### 3. `Missing & Column Breakdown`

Audits every column's inferred data type, missingness percentage, unique value count, and triggered transformations so you can decide whether to adjust custom NA tokens, drop heavily missing columns, or retain specific clinical metadata columns.

## Footer actions

* **`Save as`:** Editable target filename (always writing a clean `.csv` copy; in existing-file mode, prevents overwriting your raw dataset).
* **`Download CSV`:** Saves the cleaned UTF-8 CSV directly to your local disk.
* **`Report (.txt)`:** Generates and downloads a plain-text cleaning audit receipt documenting source file, output name, readiness scores, chosen options, and exact counts of every applied edit.
* **`Cancel`:** Closes the dialog without saving or uploading.
* **`Upload Original As-Is`** *(pre-upload mode)*: Sends the unmodified source file straight to Workspace without applying repairs.
* **`Apply Fixes & Upload`** *(pre-upload mode; labeled **`Upload CSV`** when no edits are active, or **`Save Cleaned Copy`** in existing-file mode)*: Commits the cleaned UTF-8 CSV into your current Workspace folder.

## Complete reference of the 24 core diagnostic checks

The core engine (`src/app/utils/datasetDoctor.js`, paired with `CsvDoctorService.php` for > 25 MB streaming files) evaluates **24 core structural, encoding, value-rescue, header, and sentinel checks**:

| # | Check ID | Group | Default / control | Severity | What it detects & why it matters |
| :---: | :--- | :--- | :--- | :--- | :--- |
| 1 | `unclosed_quote` | Blocking Error | Manual source fix | Error | An opening double quote (`"`) lacks a closing quote before EOF, merging subsequent rows into one corrupted field. |
| 2 | `min_geometry` | Blocking Error | Evaluated pre- & post-filter | Error | Fewer than **3 columns** or **2 non-empty data rows** (often caused by a mismatched delimiter, unskipped preamble, or overly aggressive column/row drops). |
| 3 | `excel_workbook` | Safe Fix | `Auto` (always applied) | Info | Binary `.xlsx` / `.xls` workbook converted from the selected worksheet to a flat comma-delimited UTF-8 CSV. |
| 4 | `bom_detected` | Safe Fix | `Auto` (always applied) | Warning | Hidden Unicode byte-order mark (`\uFEFF`) prepended by Excel that silently corrupts the very first column header name. |
| 5 | `legacy_encoding` | Safe Fix | `Auto` (always applied) | Warning | Non-UTF-8 byte sequences (e.g., Windows-1252 / Latin-1 exports) that break R string matching, plot labels, and header lookups. |
| 6 | `line_endings_or_nul` | Safe Fix | `Auto` (always applied) | Warning / Info | Embedded NUL bytes (which truncate C/R parsers), legacy Mac `CR`-only endings (collapsing rows into 1 line), or `CRLF` / mixed line endings — all normalized to Unix `LF`. |
| 7 | `preamble_rows` | Safe Fix | `Auto` (`Skip top rows`) | Warning | Comment headers (`#`), export title banners, or Excel `sep=` directives sitting above the true header row. |
| 8 | `non_comma_delimiter` | Safe Fix | `Auto` (`Delimiter`) | Warning | Semicolon (`;`), tab (`\t`), or pipe (`|`) field separators converted to RFC 4180 commas (`,`) to avoid `delimiters_check` rejections. |
| 9 | `disguised_na` | Safe Fix | `standardize_na` (on) | Warning | Unambiguous tokens (`na`, `n/a`, `nan`, `naan`, `null`, `none`, `missing`, Excel `#DIV/0!`/`#REF!`/`#VALUE!`/`#N/A`/etc.) and numeric-only tokens (`.`, `-`, `--`, `?`, `*`, `nd`, `n.d.`, `unk`) normalized to `NA`. |
| 10 | `infinity_values` | Safe Fix | `convert_inf` (on) | Warning | Infinite tokens (`Inf`, `+Inf`, `-Inf`, `Infinity`, `1.#INF`) from division by zero that break PCA/SVD, scaling, correlations, and model fitting. |
| 11 | `decimal_comma` | Safe Fix | `fix_decimal_comma` (on) | Warning | European decimal commas (e.g., `3,14`) converted to decimal points (`3.14`) so R parses continuous numbers instead of text. |
| 12 | `thousands_separator` | Safe Fix | `strip_thousands` (on) | Warning | Formatted grouping separators (e.g., `1,234.56`, `1.234,56`, or `12 345`) stripped so R's `fread()` reads numeric values. |
| 13 | `whitespace_padding` | Safe Fix | `trim_whitespace` (on) | Info | Leading/trailing ASCII spaces, non-breaking spaces (`NBSP`), and zero-width Unicode stripped so labels such as `Responder` and `Responder ` do not split into separate groups. |
| 14 | `blank_headers` | Safe Fix | `fix_headers` (on) | Warning | Empty column headers or pandas `Unnamed: 0` / `__EMPTY` placeholders assigned deterministic, selectable names. |
| 15 | `duplicate_headers` | Safe Fix | `fix_headers` (on) | Warning | Repeated column names disambiguated with numeric suffixes so feature selectors and R formulas do not collide. |
| 16 | `header_whitespace` | Safe Fix | `fix_headers` (on) | Warning | Multi-line wrapped Excel headers containing embedded newlines or control characters flattened into clean single-line names. |
| 17 | `empty_rows` | Safe Fix | `drop_empty_rows` (on) | Info | Blank spacer or trailing empty rows removed so they do not inflate sample counts with all-`NA` records. |
| 18 | `empty_cols` | Safe Fix | `drop_empty_cols` (on) | Info | Blank trailing spreadsheet columns containing zero measurements dropped cleanly. |
| 19 | `ragged_rows` | Safe Fix | `fix_ragged_rows` (on) | Warning | Rows shorter than the header (padded) or containing extra trailing blank commas (trimmed) aligned to the header width. |
| 20 | `ragged_overflow_nonempty` | Advisory | Read-only (never dropped) | Warning | Rows with **populated values** extending past the last column header (typically caused by an unquoted comma inside a text note). Never silently deleted. |
| 21 | `strip_units` | Optional Fix | `strip_units` (off) | Info | Inline measurement suffixes (`%`, `pg/mL`, `ng/mL`, `mg/L`, `IU/mL`, `cells/uL`, `mmol/L`, `uM`, `mM`, `kg`, `cm`, `min`, `hr`, `Hz`, etc.) or currency prefixes stripped so homogeneous numeric columns parse cleanly. |
| 22 | `censored_values` | Optional Fix | `censored_policy` (`keep`) | Warning | Limit-of-detection tokens (`<x`, `<=x`, `>x`, `>=x`, `<LOD`, `<LOQ`, `<LLOQ`, `BDL`, `BLQ`, `>ULOQ`, `undetected`) handled via `Keep as-is`, `Convert to NA`, or `Half-LOD (<x → x/2)`. |
| 23 | `mixed_numeric` | Optional Fix | `coerce_mixed_numeric` (off) | Warning | Stray non-numeric typos (e.g., `5.2o` or `pending`) inside an otherwise numeric column coerced to `NA`. |
| 24 | `sentinel_values` | Optional Fix | `sentinel_values` (empty) | Info | Extreme numeric placeholder codes (`-999`, `-9999`, `-999.9`, `9999`, `99999`, `-99`) falling outside column IQR or inverting sign, selectable per code to replace with `NA`. |

### Additional optional hygiene fixes & domain advisories

In addition to the 24 core intake checks above, `datasetDoctor.js` includes **7 opt-in dataset hygiene transforms** and **2 non-destructive biological advisories** that surface automatically when matching patterns appear:

* **Optional fixes (off by default):** `label_variants` (`merge_label_variants` — consolidates capitalization drift such as `responder` vs. `Responder`), `mixed_booleans` (`standardize_booleans` — normalizes mixed `Yes/No`, `TRUE/FALSE`, `T/F`, and `1/0` columns), `duplicate_rows` (`deduplicate_rows` — removes exact duplicate rows keeping first occurrence to avoid CV leakage), `constant_cols` (`drop_constant_cols` — drops zero-variance single-value columns), `high_na_cols` (`drop_high_na_threshold` — drops columns above `50%`, `70%`, or `90%` missingness), `header_special_chars` (`sanitize_header_chars` — replaces characters outside `A–Z`, `0–9`, `.`, `_`, `-`), and `transposed_matrix` (`transpose` — flags wide gene-in-rows matrices and offers one-click transposition to PANDORA's samples-in-rows orientation).
* **Read-only advisories (never auto-edited):** `excel_date_genes` (flags suspected Excel date-mangled gene symbols such as `1-Mar`, `2-Sep`, `1-Dec`, or `4-Oct` corresponding to `MARCH1`, `SEPT2`, `DEC1`, `OCT4`) and `duplicate_sample_ids` (alerts you when an apparent first-column ID repeats across rows so you remember to assign a `groupColumn` for donor-disjoint CV in SIMON).
