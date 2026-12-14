# Контракты

## 0. Сейчас: бэкенд команды (alif-vpn-web/backend)

По решению команды приложение подключается к бэкенду из репозитория
`ixhikmatullaev-gif/alif-vpn-web`, папка `backend/`. Экраны не менялись:
перевод путей сделан в `lib/data/api/alif_omni_api.dart`.
Выбор бэкенда: `--dart-define=OT_BACKEND=alif` (по умолчанию) или `tz`.

| Что делает приложение | Запрос к бэкенду | Что берём из ответа |
|---|---|---|
| Регистрация после согласия | `POST /devices/` `{device_identifier, platform: "android", app_version}` | `id`, `device_token` (дальше заголовки `X-Device-ID`, `X-Device-Token`) |
| Список узлов | `GET /servers/` | `id`, `city`, `status`; серверы `is_premium_only` не показываем |
| Доступ на 30 минут | `POST /sessions/` `{device_id, server_id, protocol: "wireguard", client_public_key, idempotency_key}` | `id`, `started_at`, `configuration` |
| Таймер | `GET /sessions/` + заголовок `Date` | время сервера; срок = `started_at` первой сессии + 30 минут |
| Держать сессию | `POST /sessions/{id}/heartbeat/` при каждой сверке (раз в 30 с) | без heartbeat бэкенд снимает сессию через 5 минут |
| Отключить | `DELETE /sessions/{id}/` | — |
| На нуле таймера | `DELETE /sessions/{id}/` | бэкенд сам 30 минут не считает |

Проверено на запущенном бэкенде (Django 6.1.2, SQLite): поля ответов
совпадают с тем, что читает приложение. Тест: `test/alif_api_test.dart`.

**Бэкенд перенесён в этот репозиторий (`backend/`) и доработан:**
исправлена ошибка выдачи IP (раньше любой `POST /sessions/` падал с 500),
добавлен пробный доступ на 30 минут без рекламы (`TRIAL_EXISTS` после окна),
`/health/live` и `/health/ready`, CORS для страницы мониторинга.
Подробно — `backend/PROJECT_STATUS_RU.md`.

Чего в бэкенде пока нет: удаления устройства — экран «Удалить мои данные»
показывает, что удаление станет доступно позже.

Приложение дополнительно держит у себя: одну выдачу на установку
(вторая — `TRIAL_EXISTS`) и закрытие сессии через 30 минут по часам сервера —
на случай, если `run_maintenance` не запущен.
Токен устройства хранится в SharedPreferences; когда будет Kotlin-часть,
его нужно перенести в Keystore.

Открытый ключ WireGuard (`client_public_key`, 32 байта base64) создаёт
Kotlin (`omnitunnel/keys` → `getPublicKey`). Закрытый ключ остаётся на
телефоне и в запросы не попадает.

Запуск с бэкендом на компьютере (эмулятор Android):

```bash
flutter run --dart-define=OT_FAKES=false --dart-define=OT_API_BASE=http://10.0.2.2:8000
```

Для отладки в `android/app/src/debug/AndroidManifest.xml` разрешён HTTP
(`usesCleartextTraffic`). В релизе нужен HTTPS.

---

## Пути по ТЗ (редакция 1.2) — `OT_BACKEND=tz`

ТЗ (редакция 1.2) называет пути API и методы channel, но не описывает
точный формат. Ниже — что Flutter сейчас ожидает. Всё помечено как
**допущение**: при расхождении правится один файл, экраны не трогаются.

## 1. API Django — с Evgeniy (BE-101, BE-201, BE-202, BE-301)

Файл: `lib/data/api/http_omni_api.dart`, модели — `lib/data/api/models.dart`.
Базовый путь `/api/v1`, JSON, время в UTC.

| Запрос | Что шлёт Flutter | Что ждёт в ответ |
|---|---|---|
| `POST /installations` | `{"public_key": "...", "consent_version": 1}` | любой 2xx |
| `GET /nodes` | — | список или `{"results": [...]}`; элемент `{"id", "label", "alive"}` |
| `POST /trials` | заголовок `Idempotency-Key` | `{"id", "state", "server_time", "deadline"}` |
| `GET /trials/current` | — | то же; **404 = выдачи нет** |
| `POST /peers` | заголовок `Idempotency-Key` | `{"id", "tunnel_address", "server_config": {...}}` |
| `DELETE /peers/{id}` | — | 2xx или 404 |

Ошибки: тело `{"code": "..."}`. Flutter различает коды:
`TRIAL_EXISTS` (403, вторая выдача), `NO_CAPACITY` (403, нет мест), 429 — throttle.

Состояния выдачи: `NEW`, `PROVISIONING`, `ACTIVE`, `EXPIRED`, `CANCELLED`.

**Удаление установки (US-OT08, PRI-401)** — пути в разделе 1.7 нет.
Клиент сейчас бросает `ApiNotInContract`, экран показывает
«Удаление станет доступно, когда сервер его поддержит». Конечную точку
не выдумываем: ждём, когда Evgeniy добавит её в раздел 1.7.

## 2. Kotlin method channel — с Sohipjon (MOB-101, MOB-102, MOB-202, MOB-301)

### `omnitunnel/vpn` — из ТЗ (раздел 1.8)

| Метод | Аргументы | Ответ |
|---|---|---|
| `prepareVpn` | — | `"granted"`, `"denied"`, `"denied_permanently"` |
| `connect` | `{"mode": "managed", "peerId", "tunnelAddress", "serverConfig"}` или `{"mode": "byo"}` | — |
| `disconnect` | — | — |
| `getState` | — | `"connecting"`, `"connected"`, `"disconnected"` |

Неизвестное значение Flutter считает `disconnected`: «подключено» не
показывается, пока Kotlin не сказал этого явно. Состояние опрашивается
раз в секунду; если появится EventChannel, меняется только `watchState()`.

### `omnitunnel/keys` — допущение (MOB-102)

| Метод | Ответ |
|---|---|
| `getPublicKey` | открытый ключ установки (строка) |
| `signRequest` `{"method", "path", "body"}` | заголовки доказательства владения `{"...": "..."}` |
| `reset` | — |

Схема подписи не описана в ТЗ — нужна договорённость Evgeniy + Sohipjon.

### `omnitunnel/byo` — допущение (MOB-202)

Методы `load`, `importText {"text"}`, `importFile`, `importQr`, `delete`.
Ответ: `{"status": "ok", "endpoint", "tunnelAddress"}` или
`{"status": "invalid" | "too_large" | "cancelled"}`.

**Закрытый ключ в ответе не нужен и Flutter его не читает.**
Камеру для QR и выбор файла открывает Kotlin.

## 3. Приложения через VPN (split tunneling) — для того, кто делает Kotlin

Пользователь выбирает в настройках, какие приложения идут через VPN.
Выбор хранится только на телефоне (`ot.split.mode`, `ot.split.apps`) и на
сервер не отправляется.

### `connect` — новые поля (оба режима: managed и byo)

| Поле | Значения | Что сделать в `VpnService.Builder` |
|---|---|---|
| `split` | `"all"` | ничего: весь трафик через туннель |
| | `"exclude"` | `addDisallowedApplication(pkg)` для каждого из `apps` |
| | `"only"` | `addAllowedApplication(pkg)` для каждого из `apps` |
| `apps` | список имён пакетов, по алфавиту | пакет, которого нет на телефоне (`NameNotFoundException`), пропустить |

Пример: `{"mode": "byo", "split": "exclude", "apps": ["kg.mbank"]}`.
В режиме `only` трафик остальных приложений идёт мимо туннеля, поэтому VPN
не тратит на них трафик. Смена выбора применяется при следующем `connect`.

### `omnitunnel/apps` — список приложений

| Метод | Ответ |
|---|---|
| `listApps` | `[{"package": "kg.mbank", "label": "MBANK"}, …]` |

Только приложения с иконкой на рабочем столе. В манифесте —
`<queries><intent><action android:name="android.intent.action.MAIN"/><category android:name="android.intent.category.LAUNCHER"/></intent></queries>`;
разрешение `QUERY_ALL_PACKAGES` не нужно. Иконки пока не передаются.

## 4. Умный выбор сервера

Приложение само замеряет серверы (TCP-подключение к `endpoint` из `/servers/`),
учитывает `current_load_percent` и прошлые сбои и передаёт выбранный
`server_id` в `POST /sessions/`. Пока VPN подключён, раз в минуту ищет сервер
лучше и переключается, если он лучше на 20% две проверки подряд.
Код: `lib/features/managed/server_picker.dart`. Бэкенду ничего менять не нужно.
