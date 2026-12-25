# Lumen Schedule Monitor

Cloudflare Worker для моніторингу графіків відключень ДТЕК у двох регіонах — **Київській області (`krem`)** та **м. Києві (`kem`)** — із публічним read-only API, журналом публікацій та push-сповіщеннями через Firebase Cloud Messaging (FCM HTTP v1).

Повна специфікація контракту snapshot-синхронізації та device QA: [docs/schedule-push-sync.md](../docs/schedule-push-sync.md).

## Архітектура та регіони

Worker запускається за cron `*/5 * * * *` (кожні 5 хвилин) і незалежно обробляє два регіони в окремих SQLite-backed Durable Objects (`ScheduleMonitor`):

| Регіон | `region` | Durable Object | Джерело cron | Схема snapshot | Топік snapshot | Топік екстрених |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| Київська область (ДТЕК КРЕМ) | `krem` *(default)* | `dtek-krem` | [`outage-data-ua`](https://github.com/uapowerguardkit/outage-data-ua) JSON + дзеркало (`src/outage_data_ua.ts`), fallback на прямий `dtek-krem.com.ua` (+ `/check-html` bridge) | `v: 1` (12 груп `GPV1.1`–`GPV6.2`) | `lumen_schedules_v1` | `emergency_alerts` |
| м. Київ (ДТЕК КЕМ) | `kem` | `dtek-kem` | Yasno API v2 (`src/yasno.ts`), fallback на [`outage-data-ua`](https://github.com/uapowerguardkit/outage-data-ua) `kyiv.json` (+ `/check-html?region=kem` bridge) | `v: 2` (динамічні `GPV1.1`–`GPV60.1`, до 500 груп) | `kem_lumen_schedules_v1` | `kem_emergency_alerts` |

- Помилка одного регіону в `scheduled()` ніколи не блокує виконання іншого.
- Для `krem` зберігається повна зворотна сумісність: inline-знімок у `lumen_schedules_v1`, high-priority data-only топіки `group_gpvX_Y_v2[_tomorrow]`, а також legacy-топіки `group_gpvX_Y[_tomorrow]`.
- Для `kem` використовується pointer-only push на `kem_lumen_schedules_v1` (`collapse_key: "schedule_snapshot_kem"`, `snapshotSequence`, `snapshotJournal`, `region: "kem"`, без inline `snapshot`), щоб 60+ черг укладались у ліміт 2048 байт FCM і 50 subrequests Cloudflare Workers Free tier. Клієнти завантажують повний `v: 2` знімок через `GET /api/v1/snapshot?region=kem`.
- Тексти змін графіка формуються 48-слотовим interval-diff рушієм (`src/diff.ts`) без емодзі з компактним описом зміщених, доданих і скасованих інтервалів.

## Стан, журнал і доставка

- Кожен Durable Object атомарно зберігає поточний стан, незмінний журнал публікацій (до 2048 записів) та outbox доставки до виконання зовнішніх запитів FCM.
- `SCHEDULE_KV` використовується лише для одноразового legacy-імпорту `krem`; нових записів у KV немає.
- Актуальність визначається часом публікації ДТЕК (`sourceVersion`), а не порядком завантаження: старіші версії та конфлікти однакового часу з різним вмістом відхиляються атомарно; реальні новіші переходи `A → B → A` приймаються.
- Відсутність графіка на завтра є версіонованим станом (зняття публікації скасовує недоставлені сповіщення на завтра).
- Помилка FCM залишає повідомлення в outbox; Durable Object alarm повторює доставку з паузою від 30 с до 15 хв. Прострочені повідомлення очищуються.
- Delivery uses retries rather than an exactly-once transport guarantee; FCM acceptance does not prove device delivery.

## HTTP API

Усі маршрути приймають опціональний query-параметр `region=krem|kem` (за замовчуванням `krem`; невідомий регіон повертає HTTP `400`).

### Публічні read-only маршрути (без авторизації)
- `GET /` — опис сервісу, список підтримуваних регіонів, ендпоінтів і ліміту розміру HTML (`maxHtmlBytes`: 2 MiB).
- `GET /api/v1/snapshot?region=krem|kem` — останній повний snapshot (`v: 1` або `v: 2`) та `lastCheckedAt` (`503` до першої публікації).
- `GET /api/v1/publications?region=krem|kem&after=0&limit=32&journalId=...` — пагінований журнал публікацій (`limit` 1..64) із метаданими `gap`, `reset`, `oldestSequence`, `latestSequence`, `nextAfter`, `hasMore`.

### Адміністративні маршрути
Передавайте ключ через `X-Admin-Key` або `Authorization: Bearer ...` (legacy `?key=` лишений для сумісності, не використовуйте в нових клієнтах).

- `GET|POST /check?region=krem|kem` — ручний запуск опитування (прямий DTEK для `krem`, Yasno API v2 для `kem`).
- `POST /check-html?region=krem|kem&source=desktop_bridge` — обробка HTML або канонічного JSON-скрипту з desktop / Python bridge (максимум 2 MiB UTF-8, тайм-аут читання тіла 30 с). Підтримує `dryRun=true` або заголовок `X-Dry-Run: true` для перевірки без мутації стану й пушів.
- `GET|POST /test-push?region=krem|kem&audience=group|emergency` — ізольована діагностична доставка (`type=test`) на умову `(operational_topic && lumen_diagnostics_v1)`, щоб не зачіпати старі клієнти. Для `audience=group` валідує `group` і `dayType=today|tomorrow` та приймає опціональні `title`/`body`; для `audience=emergency` використовує фіксований текст.
- `POST /test-snapshot?region=krem|kem&topic=lumen_snapshot_qa_<32hex>&sequence=1&alerts=...` — ізольована QA-доставка snapshot на випадковий QA-топік без зміни production-стану.

Коди відповідей моніторингу: `200` (`success`, `dry_run_success`, `emergency_only` без `errors`), `408` (тайм-аут), `409` (`stale_snapshot`, `conflicting_version`), `413` (перевищення розміру), `422` (некоректний графік), `503` (помилка доставки або сховища).

## Налаштування та розгортання

1. Виконайте `npm ci` у `cloudflare-worker/` та авторизуйте Wrangler.
2. Задайте секрети (ніколи не комітьте їх):
   ```powershell
   npx wrangler secret put ADMIN_KEY
   npx wrangler secret put FIREBASE_SERVICE_ACCOUNT
   ```
3. Зберігайте Durable Object binding `SCHEDULE_MONITOR` і міграцію `schedule-monitor-v1` (`new_sqlite_classes = ["ScheduleMonitor"]`) у `wrangler.toml`.
4. Перед деплоєм перевірте код і тести:
   ```powershell
   npm run typecheck
   npm test
   npx wrangler deploy --dry-run
   npm run deploy
   ```

## Desktop і Python bridge

- Скопіюйте `lumen_admin.example.json` у локальний `lumen_admin.json` і внесіть ключ. Для віддаленого Worker дозволено лише HTTPS; редиректи з admin key не виконуються.
- Інтерактивний Python bridge: `pip install -r tools/requirements.txt`, `playwright install chromium`, задайте `LUMEN_ADMIN_KEY` і запустіть `python tools/push_dtek_schedule.py --dry-run` із кореня проєкту. Тести: `python -m unittest discover -s tools -p test_push_dtek_schedule.py`.

## Протокол екстрених відключень

Спостереження екстрених відключень незалежні від версій графіка та історії й ізольовані за регіонами (`krem` / `kem`):
- Інтерпретуються лише операційні повідомлення в `#modal-attention`, `.m-attention` або `.modal-attention` (FAQ, скрипти, шаблони та антибот-сторінки ігноруються).
- Скасування потребує двох новіших неактивних спостережень з інтервалом 30 с – 20 хв.
- Bridges можуть передавати `<script id="lumen-emergency" type="application/json">{"schemaVersion":1,"active":true,"observedAt":...}</script>`. Спостереження старші за 15 хв або більш ніж на 1 хв у майбутньому відхиляються.
- Push-повідомлення `type=emergency_alert` є data-only (high priority, TTL 15 хв) і надсилаються в `emergency_alerts` (`krem`) або `kem_emergency_alerts` (`kem`).
