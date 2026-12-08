# syntax=docker/dockerfile:1.7
# RunPod Serverless for the altushki_v2_api.json workflow (Krea 2 core nodes).
# Deploy Dockerfile + handler.py + start_altushki.sh (+ download_models.sh)
# from GitHub. Leave Docker Command empty.
#
# ALL models are baked into the image at build time by download_models.sh
# (~18 GB total), so a cold worker start does not download anything.
# nastya_000002250 ships in this repo (loras/). AMTR_epoch_4 (and nastya as a
# fallback) come from the LORAS_HF_REPO HuggingFace repo and are pulled with
# the HF CLI (`hf download`).
# Build with BuildKit so tokens stay out of layers and logs (hf_token is only
# needed when the HF repo is private):
#
#   DOCKER_BUILDKIT=1 docker build \
#     --secret id=civitai_token,env=CIVITAI_TOKEN \
#     --secret id=hf_token,env=HF_TOKEN \
#     --build-arg LORAS_HF_REPO=<user>/<repo> \
#     -t altushki-comfyui .
#
# Tunable paths (ARG, all with sane defaults):
#   LORAS_DIR         build-context dir with private LoRA files (default loras)
#   LORAS_HF_REPO     HF <user>/<repo> with the private LoRA files at repo root
#   NVIDIA_ICD_JSON   stock NVIDIA Vulkan ICD to patch (default
#                     /etc/vulkan/icd.d/nvidia_icd.json)
#   VULKAN_ICD_JSON   EGL-flavored ICD to generate (default
#                     /workspace/runpod-slim/nvidia-egl-icd.json)
#
# Optional: attach a RunPod network volume to the endpoint; start_altushki.sh
# then prefers models/<dir> from the volume (MODELS_VOLUME_DIR, default
# /runpod-volume/models) over the baked-in copy. Send the API-format graph
# (altushki_v2_api.json) in input.workflow per request.

FROM runpod/worker-comfyui:5.10.0-base

# Expose a real SDK entry point in the GitHub source tree while keeping the
# ComfyUI job implementation shipped with this exact base-image version.
RUN test -f /handler.py && cp /handler.py /opt/runpod-comfyui-handler.py
COPY handler.py /handler.py

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN apt-get update && apt-get install -y --no-install-recommends \
      git ca-certificates curl wget util-linux \
    && rm -rf /var/lib/apt/lists/*

# ------------------------------------------------- Vulkan ICD (GLSL/postproc)
# GLSLShader nodes render through Vulkan. The stock NVIDIA ICD references
# libGLX_nvidia.so.0, which is absent in headless server images; rewrite it
# to libEGL_nvidia.so.0 and point the loader (VK_DRIVER_FILES) at the result.
ARG NVIDIA_ICD_JSON=/etc/vulkan/icd.d/nvidia_icd.json
ARG VULKAN_ICD_JSON=/workspace/runpod-slim/nvidia-egl-icd.json
RUN mkdir -p "$(dirname "${VULKAN_ICD_JSON}")" \
  && icd_src="" \
  && for p in "${NVIDIA_ICD_JSON}" /usr/share/vulkan/icd.d/nvidia_icd.json; do \
       if [ -f "$p" ]; then icd_src="$p"; break; fi; \
     done \
  && { [ -n "$icd_src" ] || { echo "ERROR: nvidia_icd.json not found; set NVIDIA_ICD_JSON" >&2; exit 1; }; } \
  && sed 's/libGLX_nvidia\.so\.0/libEGL_nvidia.so.0/' "$icd_src" > "${VULKAN_ICD_JSON}" \
  && grep -q 'libEGL_nvidia\.so\.0' "${VULKAN_ICD_JSON}"

ENV VK_DRIVER_FILES="${VULKAN_ICD_JSON}" \
    VK_ICD_FILENAMES="${VULKAN_ICD_JSON}"

# download_models.sh pulls the private LoRA repo with the HF CLI; make sure it
# is present in the base-image venv.
RUN uv pip install --python /opt/venv/bin/python -U huggingface_hub

# ---------------------------------------------------------------- models
# Stage the model downloader and any private LoRAs, then fetch everything the
# workflow needs into /comfyui/models. The RUN layer changes only when the
# registry (download_models.sh), LORAS_HF_REPO or the private loras/ contents
# change.
ARG LORAS_DIR=loras
COPY --chmod=0755 download_models.sh /download_models.sh
COPY ${LORAS_DIR}/ /tmp/loras-in/
ARG LORAS_HF_REPO
RUN --mount=type=secret,id=civitai_token \
    --mount=type=secret,id=hf_token \
    mkdir -p /comfyui/models/loras \
  && { cp -n /tmp/loras-in/*.safetensors /comfyui/models/loras/ 2>/dev/null || true; } \
  && rm -rf /tmp/loras-in \
  && CIVITAI_TOKEN="$(cat /run/secrets/civitai_token 2>/dev/null || true)" \
     HF_TOKEN="$(cat /run/secrets/hf_token 2>/dev/null || true)" \
     LORAS_HF_REPO="$LORAS_HF_REPO" \
     bash /download_models.sh /comfyui/models \
  && du -sh /comfyui/models/*

# The base image ships ComfyUI 0.34.0; altushki_v2_api.json uses core nodes up
# to 0.41.0 (GLSLShader, CustomCombo, ColorToRGBInt, ComfySwitchNode,
# TextGenerate, krea2 CLIPLoader type). No custom nodes are required.
# Upgrade core to the newest 0.47.x patch release and keep it pinned.
# comfy-cli performed a full clone in the base image, so tags are fetchable.
WORKDIR /comfyui
RUN test -f main.py && test -x /opt/venv/bin/python \
    && git fetch --tags origin \
    && git checkout v0.47.4

# Keep the CUDA-enabled PyTorch stack from the base image during resolution.
# The RunPod image uses uv; pip is not guaranteed to be installed in its venv.
RUN uv pip freeze --python /opt/venv/bin/python \
         | sed -n -E '/^(torch|torchvision|torchaudio)==/p' > /opt/torch-constraints.txt
RUN test -s /opt/torch-constraints.txt || { \
      echo 'No torch versions found in /opt/venv; inspect base image Python environment.' >&2; exit 1; }

# Refresh the 0.34.0 dependency set against the upgraded core requirements.
RUN uv pip install --python /opt/venv/bin/python -c /opt/torch-constraints.txt \
      -r /comfyui/requirements.txt

RUN uv pip check --python /opt/venv/bin/python

# Mount points for the volume links; start_altushki.sh replaces/uses them.
RUN mkdir -p /comfyui/models/{checkpoints,loras,text_encoders,vae}

# Startup wrapper: prefer volume models, fill any remaining gaps, exec /start.sh.
COPY --chmod=0755 start_altushki.sh /start_altushki.sh

# Preserve the base image's ComfyUI and RunPod handler startup (via the wrapper).
WORKDIR /
CMD ["/start_altushki.sh"]
