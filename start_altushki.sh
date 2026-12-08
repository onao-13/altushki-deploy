#!/usr/bin/env bash
# Container startup. This wrapper:
#   1. links model dirs from the RunPod network volume (if attached) into
#      /comfyui/models, so downloads persist on the volume instead of ephemeral
#      container disk,
#   2. copies any bundled LoRAs that are missing, then fetches missing files,
#   3. execs the base image's /start.sh (ComfyUI + RunPod handler).
#
# Optional env:
#   MODELS_VOLUME_DIR   volume path (default /runpod-volume/models)
#   CIVITAI_TOKEN       needed only if something is still missing at runtime
#   LORAS_HF_REPO       HF <user>/<repo>; private LoRAs pulled via the HF CLI
#   HF_TOKEN            HuggingFace token (only for a private LORAS_HF_REPO)
#   SKIP_MODEL_CHECK=1  skip model checks and downloads after setting up paths
set -euo pipefail

DEFAULT_VOLUME_MODELS=/runpod-volume/models
VOLUME_MODELS="${MODELS_VOLUME_DIR:-$DEFAULT_VOLUME_MODELS}"
COMFY_MODELS=/comfyui/models

log() { echo "start_altushki: $*"; }

# Preserve an explicitly configured loader path. Otherwise reuse an EGL ICD
# on the attached network volume, or use container storage when none is mounted.
custom_vk_driver="${VK_DRIVER_FILES:-}"
if [ -z "$custom_vk_driver" ]; then
  if [ -n "${VULKAN_ICD_JSON:-}" ]; then
    VK_DRIVER_FILES="$VULKAN_ICD_JSON"
  elif [ -d /runpod-volume ]; then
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

# ---------------------------------------------------------------- volume link
if [ -d "$VOLUME_MODELS" ] || { [ "$VOLUME_MODELS" = "$DEFAULT_VOLUME_MODELS" ] && mountpoint -q /runpod-volume; }; then
  for dir in checkpoints loras text_encoders vae; do
    mkdir -p "$VOLUME_MODELS/$dir"
    volume_dir="$(realpath "$VOLUME_MODELS/$dir")"
    if [ "$COMFY_MODELS/$dir" -ef "$volume_dir" ]; then
      continue
    fi
    rm -rf "${COMFY_MODELS:?}/$dir"
    ln -s "$volume_dir" "$COMFY_MODELS/$dir"
    log "linked models/$dir -> $volume_dir"
  done
else
  log "no models volume at $VOLUME_MODELS; using container storage"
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

# Resolved model paths point to the volume when attached.
/bin/bash /download_models.sh "$COMFY_MODELS"

log "all required model files ready; starting ComfyUI"
exec /start.sh
