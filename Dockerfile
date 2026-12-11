# syntax=docker/dockerfile:1.7
# RunPod Serverless for the altushki_v2_api.json workflow (Krea 2 core nodes).
# Deploy Dockerfile + handler.py + start_altushki.sh (+ download_models.sh)
# from GitHub. Leave Docker Command empty.
#
# When HF_CACHED_MODEL_REPO is set, the worker uses the RunPod Cached Models
# snapshot. Otherwise it copies models from the attached volume and downloads
# any missing files. Configure volume paths in the worker environment.

# For a hosted build with a versioned HTTPS archive accessible without
# credentials, set WORKER_VARIANT to baked-cloud and set MODEL_ARCHIVE_URL here.
ARG WORKER_VARIANT=runtime
ARG MODEL_ARCHIVE_URL=

FROM runpod/comfyui:4.1.0-comfyuiv0.46.0-cuda13.0@sha256:3c9c6676d6c8abb958a4b2ff51667087656376a54b2fb6056d28482f84d415f9 AS worker

SHELL ["/bin/bash", "-o", "pipefail", "-c"]
WORKDIR /

# The RunPod Pod image already ships ComfyUI and PyTorch for CUDA 13.0.
RUN test -f /opt/comfyui-baked/main.py \
    && ln -s /opt/comfyui-baked /comfyui

# The Serverless worker files come from the same upstream 5.10.0 revision
# used before switching the base image.
ADD --checksum=sha256:c43fcc2bfff6cbb60555d7839b902c54de8a9a55ba20caba2bbd3adf9c2886ec https://raw.githubusercontent.com/runpod-workers/worker-comfyui/724802bf26597b12255dfa8a5bfb4e6fe86bbedd/handler.py /opt/runpod-comfyui-handler.py
ADD --checksum=sha256:2793e71f2d2494b30b0e89232b38f01d012fb303aa92005a30b6dc29b52d07a0 https://raw.githubusercontent.com/runpod-workers/worker-comfyui/724802bf26597b12255dfa8a5bfb4e6fe86bbedd/src/network_volume.py /network_volume.py
ADD --chmod=0755 --checksum=sha256:052fa3ba0dda8993b8568c9a91c811b24fc3c673a62466d204cbfa2e2aa40f25 https://raw.githubusercontent.com/runpod-workers/worker-comfyui/724802bf26597b12255dfa8a5bfb4e6fe86bbedd/src/start.sh /start.sh
ADD --checksum=sha256:0239e0d55d441fcde7d5004bd1631e5be0fe878407390b805b553687fae75fc7 https://raw.githubusercontent.com/runpod-workers/worker-comfyui/724802bf26597b12255dfa8a5bfb4e6fe86bbedd/src/extra_model_paths.yaml /opt/comfyui-baked/extra_model_paths.yaml
ADD --chmod=0755 --checksum=sha256:061a7888140e522a520a5487fd41b046c49a9aaa94f7818b9abec903a31bda8a https://raw.githubusercontent.com/runpod-workers/worker-comfyui/724802bf26597b12255dfa8a5bfb4e6fe86bbedd/scripts/comfy-manager-set-mode.sh /usr/local/bin/comfy-manager-set-mode

# Cache the SDK installation and CUDA validation independently of local source files.
RUN python3.12 -m venv /opt/serverless-venv \
    && PIP_EXTRA_INDEX_URL= /opt/serverless-venv/bin/python -m pip install --no-cache-dir \
      runpod==1.12.0 requests websocket-client \
    && /opt/serverless-venv/bin/python -m pip check \
    && python3.12 -c 'import torch, torchaudio, torchvision; print("PyTorch", torch.__version__, "CUDA", torch.version.cuda); assert torch.version.cuda == "13.0"'

# ------------------------------------------------- Vulkan ICD (GLSL/postproc)
# NVIDIA driver files may only be available after the container starts.
# start_altushki.sh prepares the EGL ICD and sets the Vulkan loader paths.

# Use the base interpreter for ComfyUI and the isolated interpreter for the handler.
RUN test "$(grep -Fc '/comfyui/main.py --disable-auto-launch' /start.sh)" -eq 2 \
    && test "$(grep -Fc 'python -u /handler.py' /start.sh)" -eq 2 \
    && sed -i \
      -e 's|python -u /comfyui/main.py --disable-auto-launch|python3.12 -u /comfyui/main.py --gpu-only --disable-auto-launch|' \
      -e 's|python -u /handler.py|/opt/serverless-venv/bin/python -u /handler.py|' /start.sh \
    && test "$(grep -Fc '/comfyui/main.py --gpu-only --disable-auto-launch' /start.sh)" -eq 2

# Keep real model directories on the container disk.
RUN mkdir -p /comfyui/models/{checkpoints,loras,text_encoders,vae}

COPY handler.py /handler.py
RUN /opt/serverless-venv/bin/python -c 'from handler import load_worker_handler; load_worker_handler()'

# ---------------------------------------------------------------- models
# Keep the downloader and any local LoRAs available for startup.
ARG LORAS_DIR=loras
COPY --chmod=0755 download_models.sh /download_models.sh
COPY ${LORAS_DIR}/ /opt/altushki/loras/

# Startup wrapper: stage models locally before exec'ing /start.sh.
COPY --chmod=0755 start_altushki.sh /start_altushki.sh

# Use the existing Serverless startup wrapper instead of the Pod services.
ENTRYPOINT ["/usr/bin/tini", "-s", "-g", "--"]
CMD ["/start_altushki.sh"]

FROM debian:bookworm-slim AS model-tools
COPY --chmod=0755 download_models.sh /download_models.sh

FROM model-tools AS model-files
RUN --mount=type=bind,from=model_weights,target=/model-weights,readonly \
    /download_models.sh --copy-from /model-weights /models

FROM model-tools AS cloud-model-files
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*
ARG MODEL_ARCHIVE_URL
RUN --mount=type=secret,id=model_archive_url \
    set -eu; \
    archive_url="$MODEL_ARCHIVE_URL"; \
    if [ -f /run/secrets/model_archive_url ]; then \
      archive_url="$(cat /run/secrets/model_archive_url)"; \
    fi; \
    if [ -z "$archive_url" ]; then \
      echo "Provide MODEL_ARCHIVE_URL or the model_archive_url build secret" >&2; \
      exit 1; \
    fi; \
    /download_models.sh --fetch-archive "$archive_url" /models

# COPY --link needs the real model path because /comfyui is a symlink.
FROM worker AS baked
COPY --link --from=model-files /models/ /opt/comfyui-baked/models/
ENV ALTUSHKI_BAKED_MODELS=1

FROM worker AS baked-cloud
COPY --link --from=cloud-model-files /models/ /opt/comfyui-baked/models/
ENV ALTUSHKI_BAKED_MODELS=1

FROM worker AS runtime
FROM ${WORKER_VARIANT} AS image
