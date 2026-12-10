#!/bin/bash
set -euo pipefail

# Script to create a base Docker image for Genular

# Whether to start fresh, set 'y' to clean and start over
FRESH_START="${FRESH_START:-y}"

# Pin Debian suite (override with DEBIAN_SUITE=trixie etc. when intentionally upgrading)
DEBIAN_SUITE="${DEBIAN_SUITE:-bookworm}"

# Define image name and working directory
IMAGE_NAME="genular"
WORKING_DIR=$(pwd)
DATE_TAG=$(date +%Y_%m_%d) # Tag image with current date

# Root filesystem directory for the Docker image
ROOT_FS="${WORKING_DIR}/images/${IMAGE_NAME}"

# Optional GitHub Personal Access Token for private repositories access, passed as first script argument
GITHUB_PAT="${1:-n}"

# Function to clean up mount points on script exit (unmount dev/pts before dev)
function cleanup {
    local mp
    for mp in "${ROOT_FS}/dev/pts" "${ROOT_FS}/dev" "${ROOT_FS}/proc" "${ROOT_FS}/sys"; do
        if [ -d "$mp" ] && sudo mountpoint -q "$mp" 2>/dev/null; then
            sudo umount -lf "$mp" || true
        fi
    done
    echo "Cleanup complete: all mount points unmounted."
}
# Trap EXIT signal to ensure cleanup is called on script exit
trap cleanup EXIT

# If starting fresh, clean up any existing image directories
if [ "$FRESH_START" == "y" ]; then
    echo "Starting fresh: Removing and recreating image directory."
    sudo rm -rf "./images/${IMAGE_NAME}" && mkdir -p "./images/${IMAGE_NAME}"
fi

# Remove existing tarball of the same name, if present
if [ -f "./images/${IMAGE_NAME}_$DATE_TAG.tar" ]; then
    echo "Removing existing tarball."
    sudo rm "./images/${IMAGE_NAME}_$DATE_TAG.tar"
fi


## Build pinned Debian base image (default: bookworm / Debian 12)
env_args=()
for pass_var in MYSQL_ROOT_PASSWORD MYSQL_APP_PASSWORD TZ; do
    if [ -n "${!pass_var:-}" ]; then
        env_args+=("${pass_var}=${!pass_var}")
    fi
done

echo "Building base docker image (suite=${DEBIAN_SUITE}):"
sudo "${env_args[@]}" ./debootstrap "$ROOT_FS" "$DEBIAN_SUITE" "$FRESH_START" "$GITHUB_PAT"

echo "File-system size:"
sudo du -h --summarize "$ROOT_FS"

if [ -d "./images/${IMAGE_NAME}" ]; then
	## Create archive with Debian base system.
	(
		set -x
		sudo tar --numeric-owner --create --auto-compress --file "./images/${IMAGE_NAME}_${DATE_TAG}.tar" --directory "./images/${IMAGE_NAME}" --transform='s,^./,,' .
	)
	echo "Archive size:"
	sudo du --human-readable "./images/${IMAGE_NAME}_${DATE_TAG}.tar"
fi
# Note: Uncomment the line below to import the image directly into Docker (requires Docker CLI installed)
# sudo cat "./images/${IMAGE_NAME}_$DATE_TAG.tar" | sudo docker import - ${IMAGE_NAME}:$DATE_TAG
