---
icon: microchip
description: "Optional NVIDIA Container Toolkit setup for Docker on Debian and Ubuntu hosts, and where CPU vs. GPU applies in PANDORA v2.1.0."
---

# GPU support

{% hint style="info" %}
**Most PANDORA v2.1.0 workloads run exclusively on CPU and do not require a GPU.** The bundled R/`caret` supervised learning catalog, all four Cox proportional-hazards survival engines (`coxnet_lasso`, `coxnet_elastic`, `coxnet_ridge`, `coxph`), Data Intake Doctor preprocessing, train-only ComBat and OLS covariate residualization, R Plumber interactive/publication visualizations (PCA/MCA, PVCA/PERMANOVA, t-SNE, UMAP, correlation, clustering, ROC/DCA, SAM, Shapley/LIME, sample-size forecasting), PHP API services, and MariaDB execute on CPU. For better everyday speed, prioritize CPU cores and RAM in [Docker configuration](docker-configuration.md) before attaching a GPU.
{% endhint %}

Configure GPU passthrough only when you intend to extend the container with optional CUDA-accelerated libraries or custom Python/R deep-learning workflows inside `genular_latest`.

## 1. Prerequisites

* An **NVIDIA GPU** with a supported proprietary or open-kernel host driver already installed.
* Verify the host driver and maximum supported CUDA runtime version first:

```bash
nvidia-smi
```

* **Linux hosts:** **Docker Engine 24.0+** on Debian 12 (`bookworm`) or Ubuntu 22.04/24.04 LTS.
* **Windows (WSL2) hosts:** Install the current Windows NVIDIA driver directly on Windows and enable the WSL2 backend in Docker Desktop — do **not** install a separate Linux NVIDIA GPU driver inside your WSL2 distribution. Skip straight to Step 3 to verify `--gpus all`.

## 2. Install the NVIDIA Container Toolkit (Debian / Ubuntu)

Register NVIDIA's official signed APT repository and install `nvidia-container-toolkit`:

```bash
# Install repository transport prerequisites
sudo apt-get update
sudo apt-get install -y --no-install-recommends ca-certificates curl gnupg2

# Add the NVIDIA Container Toolkit GPG key
sudo install -d -m 0755 /usr/share/keyrings
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg

# Add the stable DEB repository
curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list > /dev/null

# Install the toolkit
sudo apt-get update
sudo apt-get install -y nvidia-container-toolkit
```

Register the NVIDIA container runtime with Docker and restart the Docker daemon:

```bash
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker
```

## 3. Smoke-Test Docker GPU Passthrough

Confirm Docker can expose your GPU to a container before starting PANDORA (choose a CUDA base tag whose version is `≤` the CUDA version printed at the top right of `nvidia-smi` on the host):

```bash
docker run --rm --gpus all nvidia/cuda:12.4.1-base-ubuntu22.04 nvidia-smi
```

When configured properly, the command prints your GPU model, driver version, and memory table cleanly.

## 4. Launch PANDORA with `--gpus all`

Add `--gpus all` (or scope to a specific card with `--gpus '"device=0"'`) to the standard persistent deployment command from [Installation](README.md):

{% code overflow="wrap" %}
```bash
docker run \
  --detach \
  --restart unless-stopped \
  --gpus all \
  --name genular_latest \
  --memory="16g" \
  --memory-swap="16g" \
  --env IS_DOCKER="true" \
  --env TZ="Europe/London" \
  --env PANDORA_APP_KEY="base64:REPLACE_WITH_32_BYTE_BASE64_KEY" \
  --volume genular_frontend_latest:/var/www/genular/pandora \
  --volume genular_backend_latest:/var/www/genular/pandora-backend \
  --volume genular_data_latest:/mnt/usrdata \
  --publish 3010:3010 \
  --publish 3011:3011 \
  --publish 3012:3012 \
  --publish 3013:3013 \
  genular/pandora:latest
```
{% endcode %}

If a container named `genular_latest` already exists without GPU passthrough, stop and remove only the container (keeping `genular_data_latest`, `genular_backend_latest`, and `genular_frontend_latest` intact) and recreate it with `--gpus all`.

## 5. Verify GPU Access Inside PANDORA

Check that `nvidia-smi` resolves inside the running PANDORA container:

```bash
docker exec -it genular_latest nvidia-smi
```

If this outputs `could not select device driver "" with capabilities: [[gpu]]` during `docker run`, confirm `sudo nvidia-ctk runtime configure --runtime=docker` updated `/etc/docker/daemon.json` and that Docker was restarted cleanly.

## 6. Optional Custom CUDA Environments

PANDORA does **not** ship a pre-installed Conda/RAPIDS stack inside `genular/pandora:latest`. If you want GPU acceleration for custom scripts or experimental Python packages (such as RAPIDS `cuML`/`cuPy` or PyTorch) executed inside the container:

* Create an isolated Python **3.10+** virtual or Conda environment inside persistent storage (avoid end-of-life runtimes such as Python 3.8 or legacy CUDA 11 toolkits).
* Match the CUDA runtime wheels or packages you install to the driver ceiling displayed by `nvidia-smi`, using the current release selector from the [NVIDIA RAPIDS installation guide](https://docs.rapids.ai/install/) or [PyTorch installation selector](https://pytorch.org/get-started/locally/).
* Keep the container's system Python (`/usr/bin/python3`) unmodified so backend utilities and dataset helper scripts remain untouched.
