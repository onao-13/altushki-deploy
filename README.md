# altushki-deploy — ComfyUI на RunPod Serverless

RunPod Serverless-деплой для workflow `altushki_v2_api.json` (Krea 2, только core-ноды ComfyUI, кастомные ноды не нужны).

## Состав репозитория

| Файл | Назначение |
|---|---|
| `Dockerfile` | Сборка образа: патч Vulkan ICD (EGL), бэкинг моделей в образ, апгрейд ComfyUI до v0.47.4 |
| `handler.py` | Обёртка над штатным handler'ом базового образа (сохранён в `/opt/runpod-comfyui-handler.py`) |
| `download_models.sh` | Реестр моделей + идемпотентный загрузчик (используется при сборке и на старте контейнера) |
| `start_altushki.sh` | Стартовый wrapper: линк volume-моделей → дозагрузка недостающего → `exec /start.sh` |
| `altushki_v2_api.json` | API-формат workflow; отправляется в каждом запросе в `input.workflow` |
| `loras/` | Приватные LoRA, поставляемые в репозитории (`nastya_000002250`; при наличии — `AMTR_epoch_4`) |

Все модели бэкятся в образ при сборке (~18 GB суммарно), поэтому холодный старт воркера ничего не скачивает.

## Модели

Целевые каталоги внутри `/comfyui/models/`:

| Файл | Каталог | Размер | Источник | SHA256 |
|---|---|---|---|---|
| `BSS_DesireX4_Amateur_INT8_ConvRot.safetensors` | `checkpoints/` | ~12.25 GB | Civitai model 2945475, version 3476529 (нужен токен) | проверяется |
| `Huihui-Qwen3-VL-4B-Instruct-abliterated-fp8_scaled.safetensors` | `text_encoders/` | ~5.24 GB | HuggingFace `ahmed22xa/Huihui-Qwen3-VL-4B-Instruct-abliterated-comfy` | проверяется |
| `qwen_image_vae.safetensors` | `vae/` | ~254 MB | HuggingFace `Comfy-Org/Qwen-Image_ComfyUI` (`split_files/vae/`) | проверяется |
| `BSS_AJlbTyIIIKu_V20_Krea2.safetensors` | `loras/` | ~218 MB | Civitai model 2757812, version 3357162 (нужен токен) | проверяется |
| `nastya_000002250.safetensors` | `loras/` | ~220 MB | из репозитория (`loras/`); фолбэк — `LORAS_HF_REPO` через HF CLI | не проверяется |
| `AMTR_epoch_4.safetensors` | `loras/` | ~220 MB | HF-репозиторий `LORAS_HF_REPO` (файл в корне), загрузка через HF CLI (`hf download`); альтернатива — файл в `loras/` при сборке | не проверяется |

Свежескачанные файлы с известным SHA256 верифицируются (`download_models.sh`); при несовпадении хеша файл удаляется и сборка/старт падает.

## Переменные окружения

### Сборка (build-time)

| Переменная | Обязательна | Описание |
|---|---|---|
| `CIVITAI_TOKEN` (build secret) | да | Токен Civitai API. Передаётся через `--secret id=civitai_token,env=CIVITAI_TOKEN`, в слои и логи не попадает |
| `LORAS_DIR` (ARG) | нет | Каталог в контексте сборки с приватными LoRA (по умолчанию `loras`) |
| `LORAS_HF_REPO` (ARG) | по ситуации | id единого HF-репозитория `<user>/<repo>` с приватными LoRA в корне; источник для `AMTR_epoch_4` и фолбэк для `nastya_000002250`. Загрузка — HF CLI (`hf download`), `HF_TOKEN` CLI читает из окружения сам |
| `HF_TOKEN` (build secret) | нет | Токен HuggingFace; нужен, только если `LORAS_HF_REPO` приватный (`--secret id=hf_token,env=HF_TOKEN`) |

### Рантайм (контейнер)

| Переменная | По умолчанию | Описание |
|---|---|---|
| `NVIDIA_ICD_JSON` | `/etc/vulkan/icd.d/nvidia_icd.json` | Исходный NVIDIA ICD внутри запущенного контейнера; запасной путь — `/usr/share/vulkan/icd.d/nvidia_icd.json` |
| `VULKAN_ICD_JSON` | `/runpod-volume/nvidia-egl-icd.json` при подключённом томе, иначе `/workspace/runpod-slim/nvidia-egl-icd.json` | Куда сохранить подготовленный EGL ICD; существующий файл с `libEGL_nvidia.so.0` используется повторно |
| `VK_DRIVER_FILES` | путь `VULKAN_ICD_JSON` | Явно заданный путь используется как есть и отключает автоматическую подготовку ICD |
| `VK_ICD_FILENAMES` | значение `VK_DRIVER_FILES` | Путь для совместимости с версиями Vulkan loader; явное значение сохраняется |
| `MODELS_VOLUME_DIR` | `/runpod-volume/models` | Каталог network volume; если существует, каталоги моделей линкуются в `/comfyui/models` вместо бэктых в образ |
| `CIVITAI_TOKEN` | — | Нужен только если на старте чего-то не хватает и это качается с Civitai |
| `LORAS_HF_REPO` / `HF_TOKEN` | — | Приватный HF-репозиторий с LoRA (файлы в корне) и токен к нему; дозагрузка приватных LoRA на старте через HF CLI (`hf download`), когда их нет ни в образе, ни на volume |
| `SKIP_MODEL_CHECK` | `0` | `1` — пропустить все проверки/загрузки и сразу передать управление `/start.sh` |

ICD подготавливается при старте до проверки моделей. Если исходного файла нет или его не удалось преобразовать, в лог пишется WARNING, а контейнер продолжает запуск; работа `GLSLShader` при этом не гарантирована. Сохранение между воркерами требует подключённого и доступного для записи network volume. Существование ICD само по себе не подтверждает доступность NVIDIA Vulkan-драйвера.

## Сборка

```bash
export CIVITAI_TOKEN=...            # токен Civitai
export HF_TOKEN=...                 # нужен, только если LORAS_HF_REPO приватный
DOCKER_BUILDKIT=1 docker build \
  --secret id=civitai_token,env=CIVITAI_TOKEN \
  --secret id=hf_token,env=HF_TOKEN \
  --build-arg LORAS_HF_REPO=<user>/<repo> \
  -t altushki-comfyui .
```

Если `AMTR_epoch_4.safetensors` положен в `loras/`, `LORAS_HF_REPO` не нужен (тогда секрет `hf_token` тоже можно не передавать).

## Деплой на RunPod

1. Запушьте репозиторий (Dockerfile + handler.py + скрипты + `loras/`).
2. Создайте Serverless Endpoint на базе этого репозитория; **Docker Command оставьте пустым**.
3. По желанию подключите network volume — тогда модели будут жить на volume, а не в ephemeral-диске воркера.
4. В каждом запросе передавайте граф в API-формате: `input.workflow` = содержимое `altushki_v2_api.json`.
