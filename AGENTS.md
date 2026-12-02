# AGENTS.md — контекст проекта

## Роль ассистента

Ты помощник по разработке проекта **«Карта секонд-хендов Беларуси»**.
Проект собирает магазины second-hand, их адреса, текущие скидки и цветовой
индикатор выгодности предложения, хранит данные в PostgreSQL/PostGIS и
публикует их на карте через QGIS и CoGIS Portal.

Общение с пользователем — на русском. Комментарии в коде и тексты интерфейса
тоже на русском. Стиль кода — простой, читаемый, с комментариями.

## Текущее состояние (02.12.2026)

- Сбор и обновление выполняются **внутри PostgreSQL**:
  - PL/Python (`py.*`) — загрузка страниц, разбор, нормализация адресов;
  - PL/pgSQL (`ingest.*`) — журнал, upsert, история, деактивация;
  - точка входа — `CALL ingest.run_all('cron')`.
- В базе **66 магазинов**: МодаМакс — 24, ЭкономСити — 20, Адзенне — 12,
  Мегахенд — 5, Happy Hand — 3, Э-Класс — 1, the ШМОТКИ — 1.
  У Happy Hand, Э-Класс и the ШМОТКИ пока только точки, без сбора акций.
  МодаМакс снова собирается (в ноябре парсер не отдавал данные).
- Схемы:
  - `catalog` — справочники и данные: `shop_sources`, `shop_changes`,
    `shop_offers`, `microdistricts`, `geocode_overrides`, `geocode_queue`;
  - `ingest` — журнал и промежуточные данные: `parse_runs`,
    `parse_run_sources`, `parse_events`, `raw_pages`, `staged_offers`,
    `staged_offers_daily`;
  - `py` — PL/Python-функции;
  - `public` — рабочая таблица `shops` (чтобы не ломать QGIS) и представления.
- Вместо удаления используется деактивация (`is_active`), история изменений —
  `catalog.shop_changes`. Деактивация разрешена только при полном и
  правдоподобном прогоне сети.
- Геокодинг **ручной**: новые точки без координат попадают в
  `catalog.geocode_queue`; экспорт/импорт CSV —
  `scripts/geocode_export.py` и `scripts/geocode_import.py`.
- Предложения по датам: `catalog.shop_offers` (403 записи на 02.12.2026).
  Адзенне отдаёт календарь на месяц, МодаМакс — цену на сегодня и события
  «Новый товар»/«Люкс», Мегахенд — календарь на 3 недели, ЭкономСити —
  только сегодня.
- Аналитика: `catalog.nearest_shops` (радиус 1000 м, иначе 5 ближайших),
  `catalog.microdistrict_scores`; 37 центров микрорайонов из OSM в
  `catalog.microdistricts`.
- QGIS-проект пересобран: 66 объектов, 7 сетей с SVG-иконками, подписи
  окрашены по выгодности и видны при масштабе крупнее 1:100000.
- PostgreSQL 18.3 + PostGIS 3.7.0. PL/Python собран под Python 3.13
  (`C:\Program Files\Python313`), `beautifulsoup4` лежит в `py313_libs/`
  (в git не попадает).
- Старые `scraper.py` и `database.py` — **архив**, в работе не используются.
- Дампы: `backups/before_ingest_schema_2026-12-02.dump`,
  `backups/before_plpython_2026-12-02.dump` и др. Каталог в git не попадает.

## Стек и окружение

- Windows, PostgreSQL 18.3 + PostGIS 3.7.0 (`F:\PostgreSQL\18`, служба
  `postgresql-x64-18`, работает под `NT AUTHORITY\NetworkService`).
- `plpython3u` установлен в базе `secondhand_map`; Python 3.13.
- `pg_cron` в Windows-сборке **отсутствует**. Расписание — системный cron на
  облачной VM после переноса базы; локально сбор запускается вручную.
  Планировщик задач Windows не используем.
- QGIS 3.42.3: `C:\Program Files\QGIS 3.42.3`.
- Python 3.10 + `venv/` — только для служебных скриптов (psycopg, dotenv).
- `beautifulsoup4==4.14.3` для PL/Python — `requirements-plpython.txt`,
  установка `scripts/install_plpython_deps.ps1` в `py313_libs/`.
- Зависимости PL/Python подключаются в `sys.path` внутри функций; путь
  `F:\secondhand-map\py313_libs` прописан в `sql/002_py.sql`. При переносе на
  другую машину путь нужно изменить.
- Строка подключения и пароль — в `.env` (в git не попадает). Не выводить
  пароль в ответах и не коммитить `.env`.
- `psql`: `F:\PostgreSQL\18\bin\psql.exe`.

## Архитектура сбора

```
cron на облачной VM (каждые 6 ч; локально — вручную)
  └─ scripts\run_ingest.ps1 → psql -c "CALL ingest.run_all('cron')"
       ├─ advisory lock (защита от параллельных прогонов)
       ├─ INSERT ingest.parse_runs
       ├─ по каждой сети:
       │    ingest.collect_source(code, run_id)
       │      py.fetch      → ingest.raw_pages
       │      py.parse_*    → ingest.staged_offers
       │    ingest.apply_source(run_id, source_id, allow_deactivate)
       │      upsert public.shops, catalog.shop_changes,
       │      catalog.geocode_queue, безопасная деактивация
       └─ ingest.cleanup() (ретеншен снапшотов и журналов)
```

Сеть изолирована: ошибка одной сети не мешает остальным и не удаляет данные.
Сбор и запись разделены по транзакциям, чтобы не держать блокировки во время
сетевых запросов.

## Карта проекта

| Путь | Назначение |
|---|---|
| `sql/001_schema.sql` | Схемы, реестр источников, журналы, снапшоты, очередь геокодинга, новые поля `shops` |
| `sql/002_py.sql` | PL/Python: `py.fetch`, `py.parse_modamax`, `py.parse_econom`, `py.parse_adzenne_listing`, `py.parse_adzenne_shop`, `py.parse_adzenne_calendar`, `py.parse_modamax_events`, `py.parse_megahend_listing`, `py.parse_megahend_shop`, `py.color_for`, `py.classify_discount`, `py.event_kind`, `py.normalize_address`, `py.city_of` |
| `sql/003_backfill.sql` | Заполнение новых полей, уникальность, выравнивание identity, ручные координаты |
| `sql/004_ingest.sql` | `ingest.stage_offer`, `stage_daily_offer`, `log_change`, `collect_source`, `apply_source`, `run_all`, `health`, `fingerprint`, `cleanup` |
| `sql/005_views.sql` | `v_shops_active`, `v_shops_all`, `v_last_runs`, `v_geocode_queue`, `v_parse_events` |
| `sql/006_offers.sql` | `v_shop_offers`, `v_offers_7d`, `catalog.offers_on(date)`, `v_offer_dates` |
| `sql/007_analytics.sql` | `catalog.microdistricts`, `nearest_shops`, `nearest_microdistrict`, `microdistrict_scores`, `v_microdistrict_scores` |
| `sql/008_new_networks.sql` | Источники и точки Мегахенд, Happy Hand, Э-Класс, the ШМОТКИ |
| `data/minsk_microdistricts.geojson` | 37 центров микрорайонов Минска из OSM (ODbL) |
| `scripts/apply_sql.ps1` | Применение миграций по порядку |
| `scripts/install_plpython_deps.ps1` | Установка `beautifulsoup4` для Python 3.13 и права для NetworkService |
| `scripts/run_ingest.ps1` | Запуск сбора с текстовым логом в `logs/` |
| `scripts/geocode_export.py` | Экспорт очереди геокодинга в CSV (`;`, UTF-8 BOM) |
| `scripts/geocode_import.py` | Импорт координат из CSV, проверка диапазона, история |
| `scripts/import_microdistricts.py` | Импорт центров микрорайонов в `catalog.microdistricts` |
| `db.py` | Подключение к PostgreSQL через `DATABASE_URL` |
| `migrate_sqlite_to_pg.py` | Одноразовый перенос из `shops.db` |
| `POSTGRES.md` | Шпаргалка по PostgreSQL/PostGIS |
| `README.md` | Краткое описание, установка, запуск |
| `qgis/` | `secondhand_local.qgz`, стиль, иконки `icons/*.svg`, превью, `build_project.py` |
| `py313_libs/` | Зависимости PL/Python (gitignored) |
| `logs/` | Текстовые логи запусков (gitignored) |
| `backups/` | Дампы (gitignored) |
| `scraper.py`, `database.py` | Архив старого файлового сбора, не использовать |

## Модель данных

`public.shops` (рабочая таблица):

| Колонка | Примечание |
|---|---|
| `id` | PK, identity |
| `source_id` | сеть, FK на `catalog.shop_sources` |
| `shop_name`, `address` | как на сайте |
| `address_norm` | нормализованный ключ, уникален вместе с `source_id` |
| `city` | канонический город (сейчас только Минск) |
| `discount`, `color` | текст акции и цвет выгодности |
| `discount_kind`, `discount_value`, `discount_percent` | структурированная скидка |
| `lat`, `lon`, `geom` | координаты и вычисляемая геометрия (Point, 4326) |
| `is_active`, `deactivated_at` | вместо удаления |
| `first_seen_at`, `last_seen_at` | первое и последнее наблюдение |
| `changed_at` | момент последнего изменения содержимого |
| `updated_at` | момент последней проверки (совместимость с QGIS) |
| `needs_geocode` | точка ждёт ручного геокодинга |
| `source_url` | ссылка на страницу магазина/акции |

Ключевые таблицы:

- `catalog.shop_sources` — реестр сетей, `min_rows` для проверки полноты;
- `ingest.parse_runs`, `parse_run_sources`, `parse_events` — журнал прогонов;
- `ingest.raw_pages` — снапшоты HTML (ретеншен 30 дней);
- `ingest.staged_offers` — разобранные предложения прогона;
- `ingest.staged_offers_daily` — предложения и события по датам;
- `catalog.shop_offers` — предложения/события по датам (сегодня и далее);
- `catalog.microdistricts` — центры микрорайонов Минска (37 точек OSM);
- `catalog.shop_changes` — история изменений;
- `catalog.geocode_queue` — точки на ручной геокодинг;
- `catalog.geocode_overrides` — ручные координаты (бывшие `CORRECTIONS`).

Запланированные дочерние таблицы: `shop_contacts`, `shop_hours`, `shop_photos`.

## Поток данных

```
py.fetch (urllib, 3 сети) → raw_pages
        ↓
py.parse_* (BeautifulSoup) → staged_offers + staged_offers_daily
        ↓
ingest.apply_source → public.shops + shop_offers + shop_changes + geocode_queue
        ↓
v_shops_active / v_shop_offers → QGIS → CoGIS Server → CoGIS Portal / Mobile
```

## Правила работы

1. Сбор данных — только через `CALL ingest.run_all(...)`; не возвращать
   файловый `database.py` в работу.
2. Не менять `py313_libs` вручную: зависимости ставятся
   `scripts/install_plpython_deps.ps1`, версии — в `requirements-plpython.txt`.
3. Перед изменениями смотреть `git status` — в дереве могут быть правки
   пользователя.
4. Не коммитить `.env`, `.pg/`, `shops.db`, `venv/`, `backups/`, `*.dump`,
   `logs/`, `py313_libs/`, `exports/`.
5. Не удалять расширение PostGIS и вычисляемую колонку `geom`.
6. Не выводить пароль PostgreSQL в чат и не хардкодить его в файлах.
7. Не возвращать Flask/HTTP-API без явной просьбы: витрина — QGIS/CoGIS.
8. После изменений SQL — применять миграции и проверять:
   `SELECT * FROM ingest.health();`, `SELECT ingest.fingerprint();`.
9. Никаких `DELETE` магазинов из парсера: только `is_active = false` и
   только при полной выдаче сети.
10. Для публичного интерфейса указывать геокодирование по данным OSM
    (Nominatim) и attribution OpenStreetMap.
11. `plpython3u` — недоверенный язык: функции создаёт только суперпользователь.
12. В PL/Python нельзя присваивать переменной с именем аргумента — это даёт
    `UnboundLocalError`. Использовать другие имена (`hdr`, `text` и т. п.).

## Основные команды

```powershell
$url = (Get-Content .env | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1) -split '=', 2 | Select-Object -Last 1

# применить миграции (идемпотентно)
powershell -NoProfile -File scripts\apply_sql.ps1

# обновить данные (полный прогон)
powershell -NoProfile -File scripts\run_ingest.ps1
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "CALL ingest.run_all('manual'::text);"

# состояние и журнал
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "SELECT * FROM ingest.health(); SELECT * FROM public.v_last_runs;"
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "SELECT * FROM ingest.parse_events ORDER BY ts DESC LIMIT 20;"

# предложения по датам и аналитика
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "SELECT * FROM public.v_offer_dates; SELECT * FROM catalog.offers_on(current_date + 1);"
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "SELECT * FROM catalog.nearest_shops(27.560, 53.900, 1000, 5);"
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "SELECT * FROM catalog.microdistrict_scores() LIMIT 10;"

# импорт центров микрорайонов (после правки data/minsk_microdistricts.geojson)
.\venv\Scripts\python.exe scripts\import_microdistricts.py

# ручной геокодинг
.\venv\Scripts\python.exe scripts\geocode_export.py
.\venv\Scripts\python.exe scripts\geocode_import.py --file exports\geocode_queue.csv --dry-run

# пересобрать QGIS-проект
& 'C:\Program Files\QGIS 3.42.3\bin\python-qgis.bat' qgis\build_project.py

# дамп с геометрией
& 'F:\PostgreSQL\18\bin\pg_dump.exe' $url -Fc --no-owner --no-privileges -f backups/secondhand_map.dump
```

## Известные проблемы и технический долг

1. Расписание появится вместе с переносом базы на облачную VM (системный
   cron). Локально сбор запускается вручную; Планировщик задач Windows не
   используем.
2. Координаты МодаМакс проверены пользователем в QGIS 02.12.2026 — визуально
   корректны. Геокодинг новых точек ручной, координаты стоит проверять при
   добавлении.
3. Кросс-сетевые дубли: «Игуменский тракт, 16» и «Голодеда, 21/1» есть и у
   МодаМакс, и у ЭкономСити. Дедупликация по физическим точкам не сделана.
4. Нормализация адресов стабильна внутри сети, но разные написания между
   сетями (ул./вул., Минск/Мiнск) не всегда сводятся к одному ключу.
5. Импорт CSV новых магазинов (Этап C) не сделан; есть только геокодинг CSV.
6. Контакты, часы работы и фото магазинов не собираются.
7. Нет тестов и CI. Функции парсеров проверялись на живых страницах и вручную.
8. Публикация в CoGIS (Server/Portal/Mobile) не сделана.
9. PL/Python зависит от системного Python 3.13 и пути `py313_libs`; при
   обновлении Python или переносе на VM требуется проверка `py.self_test`
   (пока нет — проверять `SELECT py.fetch(...)`).
10. `raw_pages` хранит HTML открытым текстом; ретеншен 30 дней настроен, но
    объём растёт (~2,8 МБ на прогон).
11. Эмодзи из акций Адзенне сохраняются только в `staged_offers.raw`;
    в `shops.discount` они вырезаны, чтобы не ломать отображение.
12. `updated_at` меняется каждый прогон, `changed_at` — только при изменении
    содержимого. Не путать.
13. Микрорайоны хранятся **центрами** из OSM, а не полигонами: официальных
    границ микрорайонов в открытых данных нет. Принадлежность магазина —
    по ближайшему центру, поэтому магазины в центре города могут попадать
    в соседний микрорайон. Для продакшна нужны полигоны (Мингорисполком,
    НКА или лицензированные данные).
14. Оценка микрорайона — тестовая формула «топ-3»: 50% средний вес трёх
    лучших адресов + 35% число адресов с предложением (до 5) + 15% средний
    вес всех адресов. Считаются уникальные `address_norm`, а не строки сетей.
    Расстояние в score не входит. Формула согласована 02.12.2026 для теста.
15. Горизонт предложений разный: Адзенне — месяц, МодаМакс — сегодня + события
    «Новый товар»/«Люкс», ЭкономСити — только сегодня. Для МодаМакс будущих
    цен нет, только события; у ЭкономСити нет будущих данных. События
    (`new_goods`, `lux`, `senior`, `weekend`) не входят в score — для будущей
    даты район может иметь score 0, если есть только события; это осознанно.
16. Happy Hand, Э-Класс и the ШМОТКИ добавлены **только точками**
    (`enabled = false`, акции не собираются). У Happy Hand на сайте есть дни
    завоза, у Э-Класс и the ШМОТКИ структурированных данных нет.
17. Мегахенд подключён: 5 точек и inline-календарь на 3 недели
    (135 предложений). «НОВЫЙ ЗАВОЗ» в календаре — событие `new_goods`,
    а не скидка. Координаты новых точек получены через Nominatim и требуют
    визуальной проверки в QGIS.

## План развития

### Этап A. Локальный пилот — сделан

PostGIS, QGIS-проект, стиль, подписи, алиасы, публикация подготовлена.

### Этап B. Модель под карточки — частично

Сделано: `city`, `is_active`, `first_seen_at`, `last_seen_at`, `changed_at`,
`discount_*`, история изменений, очередь геокодинга.
Осталось: `shop_contacts`, `shop_hours`, `shop_photos`, фото на сервере.

### Этап C. Импорт CSV новых магазинов

Отдельный этап после запуска сбора. Формат: UTF-8, `;`, списки через `|`.
Нужны `--dry-run`, отчёт по строкам, геокодинг при отсутствии координат,
upsert по `(source_id, address_norm)`, страница документации в CoGIS Portal.

### Этап D. Надёжный сбор — в основном сделан

Сделано: деактивация вместо удаления, изоляция сетей, журнал прогонов,
снапшоты HTML, advisory lock, ручной геокодинг, ретеншен, предложения по
датам (Адзенне — месяц, МодаМакс — события, ЭкономСити — сегодня).
Осталось: настроить cron при переносе на VM.

### Этап E. Перенос на VM и cron

PostgreSQL + PostGIS на VM рядом с CoGIS, роли `parser` (запись) и
`cogis_ro` (чтение), перенос `py313_libs` и правка пути в `sql/002_py.sql`,
расписание, бэкапы, health-check, переключение QGIS на прод-базу.

### Этап F. QA и документация

Проверка 56 точек, стилей и карточек; сценарии отказа сети; тесты и CI;
обновление README/POSTGRES/AGENTS; runbook.

### Этап G. Контент и аналитика — начат

Сделано:
- предложения по датам (`catalog.shop_offers`, `v_offers_7d`,
  `catalog.offers_on`);
- SVG-иконки сетей, цветные подписи, видимость подписей с 1:100000;
- `catalog.nearest_shops` (1000 м / 5 ближайших);
- 37 центров микрорайонов OSM и `catalog.microdistrict_scores`;
- 66 магазинов и 7 сетей; Мегахенд с календарём на 3 недели;
  Happy Hand, Э-Класс и the ШМОТКИ — точками.

Дальше:
1. Проверить координаты новых точек в QGIS.
2. Добавить Happy Hand события дней завоза (без дневных цен).
3. Заменить центры микрорайонов на официальные полигоны, уточнить формулу
   оценки и принадлежность магазинов.
4. Сделать в CoGIS Portal селектор даты (сегодня / завтра / 7 дней),
   кнопку «рядом со мной» и карточку микрорайона.

## В начале новой сессии

1. Прочитать этот файл.
2. Проверить `git status` и службу PostgreSQL.
3. Проверить данные и состояние сбора:
   `SELECT * FROM ingest.health();`
   `SELECT src.code, count(*) FROM shops s JOIN catalog.shop_sources src ON src.id=s.source_id GROUP BY 1;`
   `SELECT count(*), count(geom) FROM shops WHERE is_active;`
   `SELECT count(*) FROM catalog.shop_offers; SELECT count(*) FROM catalog.microdistricts;`
4. Уточнить задачу и не менять поведение, о котором не просили.
