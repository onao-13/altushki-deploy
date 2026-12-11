# altushki-deploy — ComfyUI на RunPod Serverless

RunPod Serverless-деплой для workflow `altushki_v2_api.json` (Krea 2, только core-ноды ComfyUI, кастомные ноды не нужны).

## Состав репозитория

| Файл | Назначение |
|---|---|
| `Dockerfile` | Сборка на официальном RunPod ComfyUI v0.46.0 с CUDA 13.0 |
| `handler.py` | Обёртка над Serverless handler RunPod worker-comfyui 5.10.0 |
| `download_models.sh` | Реестр моделей и загрузчик для подготовки тома и старта контейнера |
| `prepare_models_volume.sh` | Подготовка сетевого диска с моделями из CPU-пода |
| `start_altushki.sh` | Подключает веса из выбранного источника и запускает `/start.sh` |
| `altushki_v2_api.json` | API-формат workflow; отправляется в каждом запросе в `input.workflow` |
| `loras/` | Необязательные локальные файлы LoRA, включаемые в образ |

При запуске воркер выбирает один из трёх источников весов.

| Источник | Как включить | Что происходит при старте |
|---|---|---|
| Веса внутри образа | Цель сборки `baked` или `baked-cloud` | ComfyUI сразу получает доступ к файлам в `/comfyui/models`. В логе появляется `using baked model files`. |
| RunPod Cached Models | Цель `runtime`, поле **Model** и переменная `HF_CACHED_MODEL_REPO` | Скрипт проверяет наличие шести файлов в снимке и создаёт симлинки в `/comfyui/models`. В логе появляется `using RunPod cached model snapshot`. При отсутствующем снимке или файле воркер сообщает об ошибке и прекращает запуск. |
| Подключённый том | Цель `runtime`, том с моделями, пустая `HF_CACHED_MODEL_REPO` | Новый контейнер копирует каталоги весов локально через `rsync`. В логе видны `copying models from` и `local model copy completed in …s`. Затем скрипт может скачать недостающие файлы. При отсутствии каталогов на томе используются файлы на диске контейнера. |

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

## Переменные окружения и параметры сборки

### Serverless endpoint

Задайте runtime-переменные в **Manage → Edit Endpoint → Environment Variables**. Токены и ключи храните в секретах RunPod.

| Переменная | По умолчанию | Для чего нужна |
|---|---|---|
| `HF_CACHED_MODEL_REPO` | Пусто | Включает чтение Cached Models из репозитория `владелец/репозиторий`. Укажите тот же репозиторий в поле **Model** endpoint. |
| `HF_CACHED_MODEL_REVISION` | `refs/main` или единственный доступный снимок | Полный SHA из 40 символов для выбора конкретной версии, уже скачанной в кэш. Полезно, если доступно несколько снимков. |
| `HF_HUB_CACHE` | `/runpod-volume/huggingface-cache/hub` | Корень кэша Hugging Face с каталогами `models--владелец--репозиторий`. Меняйте, если кэш доступен по другому пути. |
| `MODELS_VOLUME_DIR` | `/runpod-volume/models` | Каталог на подключённом томе, из которого `rsync` берёт `checkpoints`, `loras`, `text_encoders` и `vae`. |
| `SKIP_MODEL_CHECK` | `0` | `1` пропускает проверку и скачивание недостающих моделей после копирования с тома. Копирование и проверка снимка Cached Models выполняются независимо от этого флага. |
| `ALTUSHKI_BAKED_MODELS` | `1` в целях `baked` и `baked-cloud`, иначе `0` | Служебный флаг Dockerfile. При `1` воркер сразу использует файлы внутри образа. |
| `CIVITAI_TOKEN` | Пусто | Токен для скачивания отсутствующих моделей с Civitai. Используется также при подготовке тома. |
| `LORAS_HF_REPO` | Пусто | Репозиторий `владелец/репозиторий` для скачивания недостающих LoRA через HF CLI. Файлы должны лежать в корне репозитория. Используется также при подготовке тома. |
| `HF_TOKEN` | Пусто | Токен чтения Hugging Face для скачивания файлов из приватного репозитория скриптом воркера или CPU-пода. Для заполнения Cached Models токен задаётся при выборе **Model**. |
| `NVIDIA_ICD_JSON` | `/etc/vulkan/icd.d/nvidia_icd.json` | Исходный NVIDIA ICD. Запасной путь — `/usr/share/vulkan/icd.d/nvidia_icd.json`. |
| `VULKAN_ICD_JSON` | `/runpod-volume/nvidia-egl-icd.json` в режиме тома, `/workspace/runpod-slim/nvidia-egl-icd.json` в остальных режимах | Путь, куда скрипт записывает подготовленный EGL ICD. Существующий файл с `libEGL_nvidia.so.0` используется повторно. |
| `VK_DRIVER_FILES` | Путь подготовленного EGL ICD | Явно заданный путь к готовому Vulkan ICD. Отключает его автоматическую подготовку. |
| `VK_ICD_FILENAMES` | Значение `VK_DRIVER_FILES` | Путь к Vulkan ICD для совместимости со старыми версиями загрузчика Vulkan. |

Подготовка EGL ICD выполняется до загрузки моделей. При проблеме скрипт выводит предупреждение и продолжает запуск. Узлу `GLSLShader` нужен доступный NVIDIA Vulkan-драйвер.

#### Настройки Serverless handler

| Переменная | По умолчанию | Для чего нужна |
|---|---|---|
| `COMFY_LOG_LEVEL` | `DEBUG` | Уровень логов ComfyUI, например `INFO` или `WARNING`. |
| `COMFY_API_AVAILABLE_INTERVAL_MS` | `50` | Интервал опроса HTTP API ComfyUI при запуске, в миллисекундах. |
| `COMFY_API_AVAILABLE_MAX_RETRIES` | `0` | Лимит попыток соединения. `0` продолжает опрос, пока жив процесс ComfyUI. При недоступном PID применяется лимит 500. |
| `WEBSOCKET_RECONNECT_ATTEMPTS` | `5` | Число попыток восстановить соединение с ComfyUI по WebSocket. |
| `WEBSOCKET_RECONNECT_DELAY_S` | `3` | Пауза между переподключениями по WebSocket в секундах. |
| `WEBSOCKET_TRACE` | `false` | `true` включает подробный лог кадров WebSocket. |
| `REFRESH_WORKER` | `false` | `true` просит RunPod обновить воркер после выполнения задания. |
| `NETWORK_VOLUME_DEBUG` | `false` | `true` включает дополнительные логи диагностики путей сетевого тома. |
| `COMFY_ORG_API_KEY` | Пусто | Ключ для ComfyUI API Nodes. `input.comfy_org_api_key` в запросе имеет приоритет. |
| `BUCKET_ENDPOINT_URL` | Пусто | URL S3-совместимого хранилища. Включает загрузку изображений в хранилище и возврат ссылок. При пустом поле изображения возвращаются в Base64. |
| `BUCKET_ACCESS_KEY_ID` | Пусто | Идентификатор ключа доступа для загрузки изображений в S3. |
| `BUCKET_SECRET_ACCESS_KEY` | Пусто | Секретный ключ для загрузки изображений в S3. |
| `SERVE_API_LOCALLY` | Выключено | `true` запускает ComfyUI и API Serverless handler на `0.0.0.0` для локального тестирования контейнера. |
| `PUBLIC_KEY` | Пусто | Публичный SSH-ключ. При заданном значении стартовый скрипт пытается запустить SSH-сервер в контейнере. |

#### Подготовка тома из CPU-пода

| Переменная | По умолчанию | Для чего нужна |
|---|---|---|
| `RUNPOD_VOLUME_DIR` | `/workspace` | Точка монтирования на Pod. Модели записываются в её подкаталог `models`. |
| `LORAS_DIR` | `loras/` рядом со скриптом | Локальный каталог для двух приватных LoRA, которые скрипт сначала ищет на диске. |
| `CIVITAI_TOKEN`, `LORAS_HF_REPO`, `HF_TOKEN` | Пусто | Доступ к источникам недостающих моделей. Назначение описано в таблице endpoint. |

`prepare_models_volume.sh` всегда запускает проверку моделей с `SKIP_MODEL_CHECK=0`.

### Docker BuildKit

Значения из окружения endpoint действуют при запуске контейнера. Параметры ниже передаются отдельно на этапе сборки.

| Параметр | По умолчанию | Для чего нужен |
|---|---|---|
| `WORKER_VARIANT` (ARG) | `runtime` | Выбирает итоговую цель `runtime`, `baked` или `baked-cloud`. При ручной сборке можно указать цель напрямую через `--target`. |
| `LORAS_DIR` (ARG) | `loras` | Каталог внутри контекста сборки, откуда Docker добавляет локальные LoRA в образ. |
| `MODEL_ARCHIVE_URL` (ARG) | Пусто | HTTPS URL версионированного архива для `baked-cloud`. Подходит для ссылки без учётных данных. |
| `model_archive_url` (BuildKit secret) | Отсутствует | Файл с приватной HTTPS-ссылкой для `baked-cloud`. Имеет приоритет над `MODEL_ARCHIVE_URL`. |
| `model_weights` (именованный контекст) | Отсутствует | Каталог с готовыми шестью файлами весов для цели `baked`. Передаётся через `--build-context model_weights=/path/to/models`. |

## Подготовка сетевого диска из CPU-пода

Подключите к CPU-поду тот же Network Volume, который будет читать Serverless endpoint. На Pod этот диск по умолчанию доступен в `/workspace`. Для полного набора моделей нужно около 19,3 ГБ свободного места.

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

Базовый образ включает ComfyUI v0.46.0 и PyTorch для CUDA 13.0. SDK устанавливается в отдельное Python-окружение. BuildKit сохраняет слой SDK и проверки CUDA при правке `handler.py`. Импорт изменённого обработчика проверяется заново.

```bash
docker build -t altushki-comfyui .
```

Если том заполнен, оставьте `SKIP_MODEL_CHECK=0`, чтобы увидеть в логе `present: 6, missing: 0` после копирования. Если файлы отсутствуют, задайте нужные токены в окружении endpoint. Дозагруженные файлы сохраняются на диске текущего контейнера. Для постоянного хранения подготовьте том из CPU-пода.

### Тестовый образ с весами внутри

Соберите цель `baked` на Linux-машине с Docker Buildx и доступом к каталогу готовых моделей. Передайте этот каталог как контекст `model_weights`. Сборка проверит наличие всех шести файлов из таблицы и включит их в отдельный слой образа. Для публикации укажите адрес и тег своего приватного реестра.

```bash
docker buildx build --platform linux/amd64 --target baked \
  --build-context model_weights=/path/to/models \
  --tag registry.example.com/altushki/comfyui:baked-test --push .
```

Для замера создайте отдельный RunPod Serverless endpoint из опубликованного образа и оставьте `Docker Command` пустым. Том с весами можно не подключать. В логах воркера ищите `using baked model files in /comfyui/models`. На первом запуске хост может скачать слой весов, поэтому сравнивайте полное время до готовой картинки.

### Сборка с архивом моделей из облака

Подготовьте `tar.gz` с каталогами моделей в корне архива. Из архива сборщик извлечёт только шесть файлов из таблицы.

```bash
tar -C /path/to/models -czf models-v1.tar.gz checkpoints text_encoders vae loras
```

Для встроенной GitHub-сборки RunPod укажите `ARG WORKER_VARIANT=baked-cloud` и `ARG MODEL_ARCHIVE_URL=https://…/models-v1.tar.gz` в начале Dockerfile. Используйте адрес, который доступен сборщику без передачи учётных данных. При изменении весов укажите URL с новой версией архива. Сборка скачивает архив, распаковывает его по мере загрузки и добавляет готовые модели в образ.

Для закрытого архива с подписанной ссылкой передайте файл со ссылкой как секрет BuildKit на своём сборщике. При обновлении архива можно пересобрать слой с `--no-cache-filter cloud-model-files`.

```bash
docker buildx build --platform linux/amd64 --target baked-cloud \
  --secret id=model_archive_url,src=/path/to/archive-url.txt \
  --tag registry.example.com/altushki/comfyui:baked-test --push .
```

## RunPod Cached Models

Для проверки кэша создайте отдельный Serverless endpoint с образом, собранным из обычной цели `runtime`. Оставьте **Docker Command** пустым. В поле **Model** укажите `ananona/altushki` и добавьте токен Hugging Face с правом чтения этого приватного репозитория. Токен используется RunPod для заполнения кэша.

В переменных окружения endpoint задайте `HF_CACHED_MODEL_REPO=ananona/altushki`. При таком запуске ComfyUI получает ссылки на шесть файлов из кэша RunPod в локальном `/comfyui/models`. Дополнительный том для этого теста не нужен. Файлы в репозитории могут лежать в каталогах из таблицы или в корне. При неполном наборе в логах появится список отсутствующих файлов.

Для выбора конкретного снимка задайте `HF_CACHED_MODEL_REVISION` с полным SHA уже закэшированной ревизии. По умолчанию используется `refs/main` или единственный доступный снимок. Успешное подключение видно по строке `using RunPod cached model snapshot`.

## Деплой на RunPod с сетевым томом

1. Запушьте репозиторий (Dockerfile + handler.py + скрипты + `loras/`).
2. Создайте Serverless Endpoint на базе этого репозитория; **Docker Command оставьте пустым**.
3. Подключите подготовленный сетевой том и выделите на диске контейнера свободное место под весь копируемый набор. Для шести файлов из таблицы требуется около 19,3 ГБ свободного места сверх образа.
4. В каждом запросе передавайте граф в API-формате: `input.workflow` = содержимое `altushki_v2_api.json`.
