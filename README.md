# altushki-deploy — ComfyUI на RunPod Serverless

RunPod Serverless-деплой для workflow `altushki_v2_api.json` (Krea 2, только core-ноды ComfyUI, кастомные ноды не нужны).

## Состав репозитория

| Файл | Назначение |
|---|---|
| `Dockerfile` | Сборка образа с ComfyUI v0.47.4 и скриптами запуска |
| `handler.py` | Обёртка над штатным handler'ом базового образа (сохранён в `/opt/runpod-comfyui-handler.py`) |
| `download_models.sh` | Реестр моделей и загрузчик для подготовки тома и старта контейнера |
| `prepare_models_volume.sh` | Подготовка сетевого диска с моделями из CPU-пода |
| `start_altushki.sh` | Стартовый wrapper: линк volume-моделей → дозагрузка недостающего → `exec /start.sh` |
| `altushki_v2_api.json` | API-формат workflow; отправляется в каждом запросе в `input.workflow` |
| `loras/` | Необязательные локальные файлы LoRA, включаемые в образ |

Сборка образа не скачивает модели. При запуске воркер подключает каталоги с сетевого диска и скачивает только недостающие файлы. С заранее заполненным томом воркер стартует без загрузки моделей.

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

Свежескачанные файлы с известным SHA256 верифицируются (`download_models.sh`). При несовпадении хеша скрипт считает файл недоступным и завершает загрузку с ошибкой.

## Переменные окружения

### Сборка (build-time)

| Переменная | Обязательна | Описание |
|---|---|---|
| `LORAS_DIR` (ARG) | нет | Каталог в контексте сборки с приватными LoRA (по умолчанию `loras`) |

### Рантайм (контейнер)

| Переменная | По умолчанию | Описание |
|---|---|---|
| `NVIDIA_ICD_JSON` | `/etc/vulkan/icd.d/nvidia_icd.json` | Исходный NVIDIA ICD внутри запущенного контейнера; запасной путь — `/usr/share/vulkan/icd.d/nvidia_icd.json` |
| `VULKAN_ICD_JSON` | `/runpod-volume/nvidia-egl-icd.json` при подключённом томе, иначе `/workspace/runpod-slim/nvidia-egl-icd.json` | Куда сохранить подготовленный EGL ICD; существующий файл с `libEGL_nvidia.so.0` используется повторно |
| `VK_DRIVER_FILES` | путь `VULKAN_ICD_JSON` | Явно заданный путь используется как есть и отключает автоматическую подготовку ICD |
| `VK_ICD_FILENAMES` | значение `VK_DRIVER_FILES` | Путь для совместимости с версиями Vulkan loader; явное значение сохраняется |
| `MODELS_VOLUME_DIR` | `/runpod-volume/models` | Каталог моделей на Network Volume. Для существующего каталога воркер создаёт недостающие подкаталоги и подключает их к `/comfyui/models`. Для подключённого тома по умолчанию воркер также создаёт каталог `models`, если его ещё нет |
| `CIVITAI_TOKEN` | — | Нужен только если на старте чего-то не хватает и это качается с Civitai |
| `LORAS_HF_REPO` / `HF_TOKEN` | — | Приватный HF-репозиторий с LoRA (файлы в корне) и токен к нему; дозагрузка приватных LoRA на старте через HF CLI (`hf download`), когда их нет ни в образе, ни на volume |
| `SKIP_MODEL_CHECK` | `0` | `1` — пропустить проверку наличия и скачивание моделей после подготовки путей |

ICD подготавливается при старте до проверки моделей. Если исходного файла нет или его не удалось преобразовать, в лог пишется WARNING, а контейнер продолжает запуск; работа `GLSLShader` при этом не гарантирована. Сохранение между воркерами требует подключённого и доступного для записи network volume. Существование ICD само по себе не подтверждает доступность NVIDIA Vulkan-драйвера.

## Подготовка сетевого диска из CPU-пода

Подключите к CPU-поду тот же Network Volume, который будет читать Serverless endpoint. На Pod этот диск по умолчанию доступен в `/workspace`. На диске нужно около 18 ГБ свободного места для полного набора моделей.

Задайте в окружении пода `CIVITAI_TOKEN`. Для двух приватных LoRA задайте `LORAS_HF_REPO` в формате `владелец/репозиторий` и `HF_TOKEN`, если репозиторий приватный. Файлы `AMTR_epoch_4.safetensors` и `nastya_000002250.safetensors` должны лежать в корне HF-репозитория. Если оба файла уже есть в `/workspace/models/loras` или доступны в локальном `loras/`, HF CLI и переменные для приватного репозитория не нужны. Для другого локального каталога задайте `LORAS_DIR`.

На Debian/Ubuntu установите зависимости, если их ещё нет:

```bash
apt-get update
apt-get install -y --no-install-recommends ca-certificates wget coreutils util-linux
```

Для загрузки приватных LoRA из HF, если команда `hf` ещё не установлена:

```bash
apt-get install -y --no-install-recommends python3-venv
python3 -m venv /tmp/altushki-hf
/tmp/altushki-hf/bin/python -m pip install huggingface_hub
export PATH="/tmp/altushki-hf/bin:$PATH"
```

Из каталога репозитория запустите:

```bash
bash prepare_models_volume.sh
```

Скрипт проверяет точку монтирования, создаёт `/workspace/models` и скачивает только недостающие файлы. Готовые непустые файлы повторно используются. Если диск смонтирован в другом месте, задайте `RUNPOD_VOLUME_DIR` равным точке монтирования. На Serverless этот же каталог будет доступен как `/runpod-volume/models`, что совпадает со значением `MODELS_VOLUME_DIR` по умолчанию.

## Сборка

```bash
docker build -t altushki-comfyui .
```

Если том заполнен, оставьте `SKIP_MODEL_CHECK=0`: загрузчик проверит наличие файлов и завершится без сетевых запросов. Если файлы отсутствуют, задайте нужные токены в окружении endpoint.

## Деплой на RunPod

1. Запушьте репозиторий (Dockerfile + handler.py + скрипты + `loras/`).
2. Создайте Serverless Endpoint на базе этого репозитория; **Docker Command оставьте пустым**.
3. По желанию подключите network volume — тогда модели будут жить на volume, а не в ephemeral-диске воркера.
4. В каждом запросе передавайте граф в API-формате: `input.workflow` = содержимое `altushki_v2_api.json`.
