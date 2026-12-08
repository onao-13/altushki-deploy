import importlib.util
from functools import lru_cache
from pathlib import Path

import runpod


@lru_cache(maxsize=1)
def load_worker_handler():
    # The base image (runpod/worker-comfyui) ships its own ComfyUI job handler;
    # the Dockerfile preserves it at /opt/runpod-comfyui-handler.py before this
    # file replaces /handler.py.
    source = Path("/opt/runpod-comfyui-handler.py")
    spec = importlib.util.spec_from_file_location(
        "runpod_comfyui_handler", source
    )
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Cannot load handler: {source}")

    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.handler


def handler(job):
    return load_worker_handler()(job)


if __name__ == "__main__":
    load_worker_handler()
    runpod.serverless.start({"handler": handler})
