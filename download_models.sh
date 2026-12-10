#!/usr/bin/env bash
# Download every model file the altushki_v2 workflow needs into $1 (default
# /comfyui/models), verifying SHA256 of freshly downloaded files. Files that
# are already present and non-empty are left untouched, so this is cheap to
# call both when preparing the volume and at container start.
# --link-from SOURCE TARGET links the registered files from a cached snapshot.
#
# Env:
#   CIVITAI_TOKEN   Civitai API token (required for the civitai-sourced files)
#   LORAS_HF_REPO   HF repo id (<user>/<repo>) holding the private LoRA files
#                   (AMTR_epoch_4, nastya_000002250) at the repo root; fetched
#                   with the HF CLI (`hf download`)
#   HF_TOKEN        HuggingFace token (needed only for a private LORAS_HF_REPO;
#                   picked up by the HF CLI from the environment)
#   SKIP_MODEL_CHECK=1  exit immediately without checking/downloading
set -uo pipefail

LINK_SOURCE=""
if [ "${1:-}" = "--link-from" ]; then
  if [ "$#" -ne 3 ] || [ -z "$2" ] || [ -z "$3" ]; then
    echo "Usage: $0 --link-from SOURCE TARGET" >&2
    exit 2
  fi
  LINK_SOURCE="$2"
  TARGET="$3"
else
  TARGET="${1:-/comfyui/models}"
fi

log() { echo "download_models: $*"; }

fetch() { # fetch <url> <dest> <expected_sha256_or_->
  local url="$1" dest="$2" want="$3" tmp got
  local -a args=(-q --tries=3 --retry-connrefused --timeout=120)
  # Only ever send the HF token to huggingface.co, never to other hosts.
  case "$url" in
    https://huggingface.co/*)
      [ -n "${HF_TOKEN:-}" ] && args+=(--header="Authorization: Bearer $HF_TOKEN") ;;
  esac
  tmp="$(mktemp "$dest.part.XXXXXX")" || return 1
  log "downloading $(basename "$dest")"
  if ! wget "${args[@]}" -O "$tmp" "$url" || [ ! -s "$tmp" ]; then
    rm -f -- "$tmp"
    log "ERROR: download failed: ${url%%\?*}" >&2
    return 1
  fi
  if [ "$want" != "-" ]; then
    if ! got="$(sha256sum "$tmp" | cut -d' ' -f1)" || [ "$got" != "$want" ]; then
      log "ERROR: sha256 verification failed for $(basename "$dest"): got $got want $want" >&2
      rm -f -- "$tmp"
      return 1
    fi
    log "sha256 OK: $(basename "$dest")"
  fi
  if ! chmod 644 "$tmp" || ! mv -fT -- "$tmp" "$dest"; then
    rm -f -- "$tmp"
    return 1
  fi
}

civitai_url() { # civitai_url <version_id>
  echo "https://civitai.com/api/download/models/$1?token=${CIVITAI_TOKEN:-}"
}

hf_cli() { # run the HuggingFace CLI wherever it lives
  if command -v hf >/dev/null 2>&1; then command hf "$@"
  elif command -v huggingface-cli >/dev/null 2>&1; then command huggingface-cli "$@"
  elif [ -x /opt/venv/bin/hf ]; then /opt/venv/bin/hf "$@"
  elif [ -x /opt/venv/bin/huggingface-cli ]; then /opt/venv/bin/huggingface-cli "$@"
  elif [ -x /opt/venv/bin/python ] \
    && /opt/venv/bin/python -c 'import huggingface_hub' >/dev/null 2>&1; then
    /opt/venv/bin/python -m huggingface_hub.commands.huggingface_cli "$@"
  else
    log "ERROR: HuggingFace CLI not found (hf / huggingface-cli / huggingface_hub in /opt/venv)" >&2
    return 127
  fi
}

hf_fetch() { # hf_fetch <repo_id> <filename> <dest>; auth via HF_TOKEN env
  local repo="$1" fname="$2" dest="$3" tmp
  tmp="$(mktemp -d "$dest.part.XXXXXX")" || return 1
  log "hf download $repo/$fname"
  if hf_cli download "$repo" "$fname" --repo-type model --local-dir "$tmp" \
     && [ -s "$tmp/$fname" ] \
     && chmod 644 "$tmp/$fname" \
     && mv -fT -- "$tmp/$fname" "$dest"; then
    rm -rf "$tmp"
  else
    rm -rf "$tmp"
    log "ERROR: hf download failed: $repo/$fname" >&2
    return 1
  fi
}

# --------------------------------------------------- required models registry
# Format: dest_relative_path|expected_sha256_or_-|url_or_hf:<filename>_or_empty
HF="https://huggingface.co"
declare -a MODELS=(
  # Checkpoint: [BSS] DesireX X4_Amateur INT8 ConvRot (civitai 2945475, ver 3476529)
  "checkpoints/BSS_DesireX4_Amateur_INT8_ConvRot.safetensors|7e5fdfd222bb655ce8884c27396e8e68f43b8ad70d480ffd0ed48bed8cb33a90|$(civitai_url 3476529)"
  # Text encoder: Qwen3-VL-4B-Instruct abliterated fp8_scaled, krea2 type
  "text_encoders/Huihui-Qwen3-VL-4B-Instruct-abliterated-fp8_scaled.safetensors|45fe15d359fbc6fe8773f24cebc34acedf5696d96d41a0c9a3039611ece3b866|$HF/ahmed22xa/Huihui-Qwen3-VL-4B-Instruct-abliterated-comfy/resolve/main/Huihui-Qwen3-VL-4B-Instruct-abliterated-fp8_scaled.safetensors"
  # VAE: Qwen-Image VAE (Comfy-Org official repack)
  "vae/qwen_image_vae.safetensors|a70580f0213e67967ee9c95f05bb400e8fb08307e017a924bf3441223e023d1f|$HF/Comfy-Org/Qwen-Image_ComfyUI/resolve/main/split_files/vae/qwen_image_vae.safetensors"
  # LoRA: [BSS] AJlbTyIIIKu v2.0 (civitai 2757812, ver 3357162)
  "loras/BSS_AJlbTyIIIKu_V20_Krea2.safetensors|ca5a97ed8a999b32b9d1059bfe8372e65046fa98861fef091471fb9293021460|$(civitai_url 3357162)"
  # LoRA: AMTR (Amateur photo) - private; hf:<file> = HF CLI download from LORAS_HF_REPO
  "loras/AMTR_epoch_4.safetensors|-|hf:AMTR_epoch_4.safetensors"
  # LoRA: Nastya character - ships in the repo (loras/); LORAS_HF_REPO is a fallback
  "loras/nastya_000002250.safetensors|-|hf:nastya_000002250.safetensors"
)

if [ -n "$LINK_SOURCE" ]; then
  model_paths=()
  sources=()
  missing=0
  for entry in "${MODELS[@]}"; do
    rel="${entry%%|*}"
    src="$LINK_SOURCE/$rel"
    if [ ! -e "$src" ] && [ -e "$LINK_SOURCE/${rel##*/}" ]; then
      src="$LINK_SOURCE/${rel##*/}"
    fi
    if [ ! -f "$src" ] || [ ! -s "$src" ]; then
      log "ERROR: missing or empty model file: $src" >&2
      missing=1
    fi
    model_paths+=("$rel")
    sources+=("$src")
  done
  [ "$missing" -eq 0 ] || exit 1
  for index in "${!model_paths[@]}"; do
    rel="${model_paths[$index]}"
    mkdir -p "$TARGET/${rel%/*}" && ln -sfnT -- "${sources[$index]}" "$TARGET/$rel" || exit 1
  done
  log "linked ${#model_paths[@]} required model files to $TARGET"
  exit 0
fi

if [ "${SKIP_MODEL_CHECK:-0}" = "1" ]; then
  log "SKIP_MODEL_CHECK=1; skipping model check and downloads"
  exit 0
fi

# ------------------------------------------------------------------- checking
missing=()
present=0
for entry in "${MODELS[@]}"; do
  IFS='|' read -r rel sha url <<< "$entry"
  if [ -s "$TARGET/$rel" ]; then
    present=$((present + 1))
  else
    missing+=("$rel|$sha|$url")
  fi
done
log "$TARGET: present: $present, missing: ${#missing[@]}"

if [ "${#missing[@]}" -eq 0 ]; then
  log "all $present required model files present"
  exit 0
fi

# ------------------------------------------------------------------ downloads
failed=()
for entry in "${missing[@]}"; do
  IFS='|' read -r rel sha url <<< "$entry"
  mkdir -p "$TARGET/$(dirname "$rel")"
  ok=0
  case "$url" in
    hf:*) # private LoRA from the LORAS_HF_REPO repo, fetched with the HF CLI
      if [ -z "${LORAS_HF_REPO:-}" ]; then
        log "WARNING: $rel has no source (provide the file or set LORAS_HF_REPO)" >&2
      elif hf_fetch "$LORAS_HF_REPO" "${url#hf:}" "$TARGET/$rel"; then
        log "downloaded (no sha256 to verify): $rel"
        ok=1
      fi
      ;;
    "")
      log "WARNING: $rel has no source URL in the registry" >&2 ;;
    https://civitai.com/*)
      if [ -z "${CIVITAI_TOKEN:-}" ]; then
        log "ERROR: CIVITAI_TOKEN is required to download $rel" >&2
      elif fetch "$url" "$TARGET/$rel" "$sha"; then
        ok=1
      fi ;;
    *)
      if fetch "$url" "$TARGET/$rel" "$sha"; then
        ok=1
      fi ;;
  esac
  [ "$ok" = 1 ] || failed+=("$rel")
done

if [ "${#failed[@]}" -gt 0 ]; then
  log "ERROR: ${#failed[@]} model file(s) could not be provided:" >&2
  printf '  - %s\n' "${failed[@]}" >&2
  log "Hint: Civitai downloads need CIVITAI_TOKEN; provide the private LoRA files or set LORAS_HF_REPO (and HF_TOKEN for a private repo)." >&2
  exit 1
fi

log "all required model files ready in $TARGET"
