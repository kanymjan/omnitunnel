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

**Что нужно поправить в бэкенде, чтобы подключение заработало:**

1. **Ошибка в выдаче IP.** `_allocate_ipv4` в `api/views.py` возвращает объект
   `IPv4Address`, а поле `internal_ip` ждёт строку: любой `POST /sessions/`
   с WireGuard падает с HTTP 500. Исправление в одну строку:
   `return str(address)` вместо `return address`.
2. **Бесплатная сессия требует рекламу.** Без подтверждённого просмотра
   `POST /sessions/` отвечает 403 «нужно подтвердить рекламу», а рекламной
   сети нет. Нужен пробный режим на 30 минут без рекламы. Пока его нет,
   приложение покажет «Что-то пошло не так» (код `AD_REQUIRED`).
3. **Нет `/health/live` и `/health/ready`** — мониторинг пока судит по `GET /servers/`.
4. **Нет удаления устройства** — экран «Удалить мои данные» показывает,
   что удаление станет доступно позже.

Что держит приложение, пока этого нет в бэкенде: одна выдача на установку
(вторая — `TRIAL_EXISTS`) и закрытие сессии через 30 минут по часам сервера.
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
