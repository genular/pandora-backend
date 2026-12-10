---
icon: bullseye-arrow
description: "Run your first PANDORA v2.1.0 analysis in five minutes or install, tune, and upgrade a self-hosted Docker deployment."
---

# Quick start

Whether you are analyzing data on the hosted instance at [https://pandora.atomic-lab.org](https://pandora.atomic-lab.org) or running PANDORA locally on Docker at `http://localhost:3010`, choose your starting path below.

* **Using a hosted instance?** Jump straight into the [5-minute first analysis](first-analysis-walkthrough.md) using the bundled Berry tuberculosis transcriptome cohort pair.
* **Self-hosting with Docker?** Follow [Installation](installation/README.md) first, size CPU and RAM with [Docker configuration](installation/docker-configuration.md), and bookmark [Reinstallation & upgrades](reinstallation.md) for safe backups and future container updates.

<table data-view="cards" data-full-width="false"><thead><tr><th>Guide</th><th data-type="content-ref">Link</th><th data-hidden data-card-target data-type="content-ref">Target</th><th data-hidden data-card-cover data-type="files">Cover</th></tr></thead><tbody><tr><td><strong>1. 5-minute first analysis</strong><br>Import <code>berry_tb_uk_transcriptomics</code>, explore PCA, train SIMON AutoML, validate externally, and export a report.</td><td><a href="first-analysis-walkthrough.md">first-analysis-walkthrough.md</a></td><td><a href="first-analysis-walkthrough.md">first-analysis-walkthrough.md</a></td><td><a href="../../.gitbook/assets/discovery-smart-guide.png">discovery-smart-guide.png</a></td></tr><tr><td><strong>2. Installation</strong><br>Deploy a persistent <code>genular/pandora:latest</code> Docker container with ports <code>3010–3013</code> and named volumes.</td><td><a href="installation/README.md">README.md</a></td><td><a href="installation/README.md">README.md</a></td><td><a href="../../.gitbook/assets/overview-platform-architecture.png">overview-platform-architecture.png</a></td></tr><tr><td><strong>3. Docker configuration</strong><br>Allocate CPU, RAM, swap, disk, and WSL2 limits for the 6-worker PM2 R pool and concurrent cron jobs.</td><td><a href="installation/docker-configuration.md">docker-configuration.md</a></td><td><a href="installation/docker-configuration.md">docker-configuration.md</a></td><td><a href="../../.gitbook/assets/dashboard-telemetry-badges.png">dashboard-telemetry-badges.png</a></td></tr><tr><td><strong>4. Reinstallation &amp; upgrades</strong><br>Upgrade in place while preserving user data, back up MariaDB and volumes, or perform a clean wipe.</td><td><a href="reinstallation.md">reinstallation.md</a></td><td><a href="reinstallation.md">reinstallation.md</a></td><td><a href="../../.gitbook/assets/dashboard-overview.png">dashboard-overview.png</a></td></tr></tbody></table>

{% hint style="tip" %}
Need to pass an NVIDIA GPU into a Linux Docker container for optional custom extensions? See [GPU support](installation/gpu-support.md) (standard R/`caret`/Cox models and diagnostics run entirely on CPU). For creating your first account and storing your 32-character personal recovery key, see [Account creation](../../general/user-account/account-creation.md).
{% endhint %}
