#!/usr/bin/env bash
# Populate the network volume attached to a RunPod Pod.
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
volume_dir="${RUNPOD_VOLUME_DIR:-/workspace}"
target="$volume_dir/models"
loras_dir="${LORAS_DIR:-$repo_dir/loras}"

if ! mountpoint -q -- "$volume_dir"; then
  printf 'prepare_models_volume: %s is not a mount point; attach the network volume first\n' "$volume_dir" >&2
  exit 1
fi

mkdir -p "$target"/{checkpoints,loras,text_encoders,vae}

# Seed the two private LoRAs from local files, when supplied. The downloader
# will fetch any still missing from LORAS_HF_REPO.
tmp=""
trap 'if [ -n "$tmp" ]; then rm -f -- "$tmp"; fi' EXIT
for name in AMTR_epoch_4.safetensors nastya_000002250.safetensors; do
  dest="$target/loras/$name"
  if [ ! -s "$dest" ] && [ -f "$loras_dir/$name" ] && [ -s "$loras_dir/$name" ]; then
    tmp="$(mktemp "$dest.part.XXXXXX")"
    cp -- "$loras_dir/$name" "$tmp"
    chmod 644 "$tmp"
    mv -fT -- "$tmp" "$dest"
    tmp=""
  fi
done

SKIP_MODEL_CHECK=0 bash "$repo_dir/download_models.sh" "$target"
