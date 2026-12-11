#!/usr/bin/env bash
# Container startup. This wrapper:
#   1. copies model files from the RunPod volume to local /comfyui/models,
#   2. copies any bundled LoRAs that are missing, then fetches missing files,
#   3. execs the base image's /start.sh (ComfyUI + RunPod handler).
# The baked image already includes the model files and goes straight to step 3.
# RunPod Cached Models uses links to an existing Hugging Face snapshot.
#
# Optional env:
#   HF_CACHED_MODEL_REPO      repo enabled in RunPod Cached Models (owner/name)
#   HF_CACHED_MODEL_REVISION  optional exact commit SHA to use from the cache
#   HF_HUB_CACHE              cache root (default /runpod-volume/huggingface-cache/hub)
#   MODELS_VOLUME_DIR   volume path (default /runpod-volume/models)
#   CIVITAI_TOKEN       needed only if something is still missing at runtime
#   LORAS_HF_REPO       HF <user>/<repo>; private LoRAs pulled via the HF CLI
#   HF_TOKEN            HuggingFace token (only for a private LORAS_HF_REPO)
#   SKIP_MODEL_CHECK=1  skip model checks and downloads after the local copy
set -euo pipefail

VOLUME_MODELS="${MODELS_VOLUME_DIR:-/runpod-volume/models}"
COMFY_MODELS=/comfyui/models
CACHED_MODEL_REPO="${HF_CACHED_MODEL_REPO:-}"

log() { echo "start_altushki: $*"; }

resolve_cached_snapshot() {
  local cache_dir="${HF_HUB_CACHE:-/runpod-volume/huggingface-cache/hub}"
  local revision="${HF_CACHED_MODEL_REVISION:-}"
  local repo_dir snapshot
  local -a candidates=()

  if [[ ! "$CACHED_MODEL_REPO" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    log "ERROR: HF_CACHED_MODEL_REPO must be in owner/name format" >&2
    return 1
  fi
  repo_dir="$cache_dir/models--${CACHED_MODEL_REPO%/*}--${CACHED_MODEL_REPO#*/}"

  if [ -z "$revision" ] && [ -f "$repo_dir/refs/main" ]; then
    revision="$(<"$repo_dir/refs/main")"
  fi
  if [ -z "$revision" ]; then
    for snapshot in "$repo_dir"/snapshots/*; do
      if [[ -d "$snapshot" && "${snapshot##*/}" =~ ^[0-9a-f]{40}$ ]]; then
        candidates+=("$snapshot")
      fi
    done
    if [ "${#candidates[@]}" -gt 1 ]; then
      log "ERROR: several cached snapshots at $repo_dir; set HF_CACHED_MODEL_REVISION" >&2
      return 1
    fi
    if [ "${#candidates[@]}" -eq 1 ]; then
      revision="${candidates[0]##*/}"
    fi
  fi
  snapshot="$repo_dir/snapshots/$revision"
  if [[ ! "$revision" =~ ^[0-9a-f]{40}$ ]] || [ ! -d "$snapshot" ]; then
    log "ERROR: cached model $CACHED_MODEL_REPO is unavailable at $snapshot; check Model in RunPod" >&2
    return 1
  fi
  realpath -e -- "$snapshot"
}

# Preserve an explicitly configured loader path. Otherwise reuse an EGL ICD
# on the attached network volume, or use container storage when none is mounted.
custom_vk_driver="${VK_DRIVER_FILES:-}"
if [ -z "$custom_vk_driver" ]; then
  if [ -n "${VULKAN_ICD_JSON:-}" ]; then
    VK_DRIVER_FILES="$VULKAN_ICD_JSON"
  elif [ "${ALTUSHKI_BAKED_MODELS:-0}" != "1" ] \
    && [ -z "$CACHED_MODEL_REPO" ] && [ -d /runpod-volume ]; then
    VK_DRIVER_FILES=/runpod-volume/nvidia-egl-icd.json
  else
    VK_DRIVER_FILES=/workspace/runpod-slim/nvidia-egl-icd.json
  fi
fi
export VK_DRIVER_FILES
export VK_ICD_FILENAMES="${VK_ICD_FILENAMES:-$VK_DRIVER_FILES}"

if [ -n "$custom_vk_driver" ]; then
  if [ ! -f "$VK_DRIVER_FILES" ]; then
    log "WARNING: VK_DRIVER_FILES=$VK_DRIVER_FILES does not exist; GLSLShader nodes may fail" >&2
  fi
elif ! grep -q 'libEGL_nvidia\.so\.0' "$VK_DRIVER_FILES" 2>/dev/null; then
  icd_src=""
  for p in "${NVIDIA_ICD_JSON:-/etc/vulkan/icd.d/nvidia_icd.json}" /usr/share/vulkan/icd.d/nvidia_icd.json; do
    if [ -f "$p" ]; then icd_src="$p"; break; fi
  done
  if [ -n "$icd_src" ] && [ "$icd_src" != "$VK_DRIVER_FILES" ]; then
    icd_tmp=""
    if mkdir -p "$(dirname "$VK_DRIVER_FILES")" \
      && icd_tmp="$(mktemp "${VK_DRIVER_FILES}.XXXXXX")" \
      && sed 's/libGLX_nvidia\.so\.0/libEGL_nvidia.so.0/' "$icd_src" > "$icd_tmp" \
      && grep -q 'libEGL_nvidia\.so\.0' "$icd_tmp" \
      && chmod 644 "$icd_tmp" \
      && mv -f "$icd_tmp" "$VK_DRIVER_FILES"; then
      log "prepared Vulkan ICD at $VK_DRIVER_FILES"
    else
      [ -z "$icd_tmp" ] || rm -f "$icd_tmp"
      log "WARNING: failed to prepare Vulkan ICD from $icd_src; GLSLShader nodes may fail" >&2
    fi
  else
    log "WARNING: NVIDIA Vulkan ICD source not found or equals destination; GLSLShader nodes may fail" >&2
  fi
fi

if [ "${ALTUSHKI_BAKED_MODELS:-0}" = "1" ]; then
  log "using baked model files in $COMFY_MODELS"
  exec /start.sh
fi

# ---------------------------------------------------- local model directories
if [ -L "$COMFY_MODELS" ]; then
  log "ERROR: expected a local model directory at $COMFY_MODELS" >&2
  exit 1
fi

volume_dirs=()
for dir in checkpoints loras text_encoders vae; do
  if [ -L "$COMFY_MODELS/$dir" ]; then
    rm -- "$COMFY_MODELS/$dir"
  fi
  mkdir -p "$COMFY_MODELS/$dir"
  if [ -d "$VOLUME_MODELS/$dir" ]; then
    volume_dirs+=("$VOLUME_MODELS/$dir")
  fi
done

if [ -n "$CACHED_MODEL_REPO" ]; then
  cached_snapshot="$(resolve_cached_snapshot)"
  /bin/bash /download_models.sh --link-from "$cached_snapshot" "$COMFY_MODELS"
  log "using RunPod cached model snapshot $cached_snapshot"
  exec /start.sh
fi

if [ "${#volume_dirs[@]}" -gt 0 ]; then
  log "copying models from $VOLUME_MODELS to $COMFY_MODELS"
  copy_started=$SECONDS
  # Resolve source symlinks to local files. Ignore unfinished model downloads.
  if ! rsync -rLt --omit-dir-times --exclude='*.part.*' --stats -- \
    "${volume_dirs[@]}" "$COMFY_MODELS/"; then
    log "ERROR: failed to copy models to $COMFY_MODELS" >&2
    df -h "$COMFY_MODELS" >&2
    exit 1
  fi
  log "local model copy completed in $((SECONDS - copy_started))s"
else
  log "no model directories found at $VOLUME_MODELS; using container storage"
fi

# Use included LoRAs as a fallback without replacing existing models.
for src in /opt/altushki/loras/*.safetensors; do
  dest="$COMFY_MODELS/loras/${src##*/}"
  if [ -f "$src" ] && [ -s "$src" ] && [ ! -s "$dest" ]; then
    tmp="$(mktemp "$dest.part.XXXXXX")"
    if ! cp -- "$src" "$tmp" || ! chmod 644 "$tmp" || ! mv -fT -- "$tmp" "$dest"; then
      rm -f -- "$tmp"
      exit 1
    fi
  fi
done

if [ "${SKIP_MODEL_CHECK:-0}" = "1" ]; then
  log "SKIP_MODEL_CHECK=1; skipping model check and downloads"
  exec /start.sh
fi

/bin/bash /download_models.sh "$COMFY_MODELS"

log "all required model files ready; starting ComfyUI"
exec /start.sh
