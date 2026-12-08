# syntax=docker/dockerfile:1.7
# RunPod Serverless for the altushki_v2_api.json workflow (Krea 2 core nodes).
# Deploy Dockerfile + handler.py + start_altushki.sh (+ download_models.sh)
# from GitHub. Leave Docker Command empty.
#
# The worker reads models from the attached volume at startup (default
# /runpod-volume/models) and downloads only missing files. Configure
# model credentials and Vulkan paths in the worker environment.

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
# NVIDIA driver files may only be available after the container starts.
# start_altushki.sh prepares the EGL ICD and sets the Vulkan loader paths.

# download_models.sh pulls the private LoRA repo with the HF CLI; make sure it
# is present in the base-image venv.
RUN uv pip install --python /opt/venv/bin/python -U huggingface_hub

# ---------------------------------------------------------------- models
# Keep the downloader and any local LoRAs available for startup.
ARG LORAS_DIR=loras
COPY --chmod=0755 download_models.sh /download_models.sh
COPY ${LORAS_DIR}/ /opt/altushki/loras/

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

# Use estimate-based model loading in both worker startup modes.
RUN test "$(grep -Fc '/comfyui/main.py --disable-auto-launch' /start.sh)" -eq 2 \
    && sed -i 's|/comfyui/main.py --disable-auto-launch|/comfyui/main.py --disable-dynamic-vram --disable-auto-launch|' /start.sh \
    && test "$(grep -Fc '/comfyui/main.py --disable-dynamic-vram --disable-auto-launch' /start.sh)" -eq 2

# Mount points for the volume links; start_altushki.sh replaces/uses them.
RUN mkdir -p /comfyui/models/{checkpoints,loras,text_encoders,vae}

# Startup wrapper: prefer volume models, fill any remaining gaps, exec /start.sh.
COPY --chmod=0755 start_altushki.sh /start_altushki.sh

# Preserve the base image's ComfyUI and RunPod handler startup (via the wrapper).
WORKDIR /
CMD ["/start_altushki.sh"]
