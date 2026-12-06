# Бэкенд OmniTunnel

Основа — бэкенд из репозитория `ixhikmatullaev-gif/alif-vpn-web` (папка `backend/`).
По решению команды он перенесён сюда и доработан, чтобы к нему подключались
приложение, мониторинг и демо.

## Что изменено по сравнению с исходником

- **Ошибка выдачи IP исправлена.** `_allocate_ipv4` возвращал объект `IPv4Address`,
  и каждый `POST /sessions/` с WireGuard падал с HTTP 500. Теперь возвращается строка.
- **Пробный доступ без рекламы** (`PILOT_TRIAL_ENABLED=true`, `PILOT_TRIAL_MINUTES=30`).
  Одно окно на устройство, начало — время сервера (`Device.trial_started_at`).
  Внутри окна можно переподключаться; после — `403 {"code": "TRIAL_EXISTS"}`.
  Когда окно закончилось, `run_maintenance` переводит сессии в `revoke_pending`,
  и агент узла снимает пир. Реклама работает как раньше, если передать `ad_view_id`.
- **`GET /api/v1/health/live`** — процесс жив, база не трогается.
  **`GET /api/v1/health/ready`** — проверка базы; при сбое 503, без адреса базы и пароля.
- **CORS только для мониторинга:** GET к `/health/` и `/servers/` с адресов из
  `CORS_MONITOR_ORIGINS` (по умолчанию `https://kanymjan.github.io`). Остальные пути закрыты.
- **`DB_ENGINE=sqlite`** — запуск на своём компьютере без PostgreSQL.
- **Тесты:** `python manage.py test api` — 9 тестов (пробный доступ, повторная выдача,
  истечение, уникальные IP, health, CORS).

## Быстрый запуск на Windows (без PostgreSQL)

```powershell
cd backend
python -m venv venv
venv\Scripts\Activate.ps1
pip install -r requirements.txt
copy .env.example .env      # и вписать свой DJANGO_SECRET_KEY
python manage.py migrate
python manage.py test api
python manage.py createsuperuser
python manage.py runserver 127.0.0.1:8000
```

В отдельном окне (истечение пробного доступа и проверка узлов):

```powershell
venv\Scripts\Activate.ps1
python manage.py run_maintenance --loop --interval 30
```

Сервер добавляется в админке `http://127.0.0.1:8000/admin/` (см. ниже).
Приложение на эмуляторе: `flutter run --dart-define=OT_FAKES=false --dart-define=OT_API_BASE=http://10.0.2.2:8000`.

---

## Исходное описание (Alif VPN)

## Что реализовано в Django

- JWT регистрация, вход, обновление и отзыв refresh-токена.
- Регистрация устройства и аутентификация по токену устройства.
- Профиль, список серверов, создание/просмотр/завершение VPN-сессий и heartbeat.
- Защищённый nonce для рекламного просмотра и проверка HMAC callback.
- API статуса подписки, покупки, восстановления и входящих уведомлений магазина.
- API check-in/acknowledgement VPN-агента, выпуск одноразового токена узла.
- Команда обслуживания истёкших сессий, подписок, рекламных nonce и недоступных узлов.

## Что добавлено для узлов

`vpn_agent/` содержит Linux-агент MVP для применения и отзыва WireGuard peers.
Он работает только с HTTPS API и не исполняет произвольные команды от сервера.
См. `vpn_agent/README.md`.

## Что ещё требует внешней настройки или разработки

- Развёртывание VPN-узла Linux, настройка WireGuard, firewall/NAT и домена/HTTPS.
- Проверка Xray/Reality: серверный адаптер агента пока отсутствует.
- App Store / Google Play: нужны аккаунты, ключи API и проверяющая интеграция;
  endpoints покупок сейчас закрываются с HTTP 503.
- Рекламная сеть: нужен конкретный провайдер и его формат подписи/callback;
  задайте `AD_CALLBACK_SECRET` только для подходящего HMAC-адаптера.
- Production-защита агента: сейчас статический токен в заголовках; для выпуска
  следует включить mTLS, HTTPS, ротацию секретов и мониторинг.

## Запуск backend в PowerShell

Из каталога Django-проекта:

```powershell
..\venv\Scripts\Activate.ps1
python manage.py migrate
python manage.py check
python manage.py runserver 127.0.0.1:8000
```

В отдельном окне для периодического обслуживания:

```powershell
..\venv\Scripts\Activate.ps1
python manage.py run_maintenance --loop --interval 30
```

## Локальные адреса

- Админка: `http://127.0.0.1:8000/admin/`
- API base: `http://127.0.0.1:8000/api/v1/`
- Список серверов: `http://127.0.0.1:8000/api/v1/servers/`
- Регистрация: `http://127.0.0.1:8000/api/v1/auth/register/`
- Вход: `http://127.0.0.1:8000/api/v1/auth/login/`
- Android Emulator API base: `http://10.0.2.2:8000/api/v1/`

Добавьте Server в админке и укажите endpoint, `supported_protocols=["wireguard"]`,
WireGuard public key, порт, address pool CIDR и DNS. Переведите status в `active`.
Для тестирования локально сначала подключите реальный Linux WireGuard-узел и
агент; одна только запись Server в админке не создаёт работающий VPN-туннель.

## API маршруты

| Метод | Путь | Назначение |
|---|---|---|
| POST | `/auth/register/` | Регистрация и выдача JWT |
| POST | `/auth/login/` | Вход и выдача JWT |
| POST | `/auth/token/refresh/` | Ротация access/refresh токена |
| POST | `/auth/logout/` | Отзыв refresh-токена |
| POST | `/devices/` | Регистрация устройства |
| GET, DELETE | `/me/` | Профиль, удаление аккаунта |
| GET | `/health/live`, `/health/ready` | Проверки для мониторинга |
| GET | `/servers/` | Доступные VPN-серверы |
| POST, GET | `/sessions/` | Создание и список VPN-сессий |
| POST | `/sessions/{uuid}/heartbeat/` | Heartbeat сессии |
| DELETE | `/sessions/{uuid}/` | Завершение сессии |
| POST | `/ad-views/` | Запрос nonce для рекламы |
| POST | `/ad-views/{uuid}/verify/` | Верификация рекламного callback |
| GET | `/subscription/` | Статус подписки |
| POST | `/subscription/purchases/` | Проверка покупки (пока 503) |
| POST | `/subscription/restore/` | Восстановление покупки (пока 503) |
| POST | `/webhooks/store-notifications/` | Уведомления магазина (пока 503) |
| POST | `/agent/check-in/` | Статус узла и получение изменений |
| POST | `/agent/acknowledgements/` | Подтверждение применения |

Все пути таблицы добавляются к `http://127.0.0.1:8000/api/v1`.
