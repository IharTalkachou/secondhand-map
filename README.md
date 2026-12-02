# Карта секонд-хендов Беларуси

Проект собирает акции магазинов second-hand, геокодирует адреса, хранит точки
в PostgreSQL/PostGIS и публикует их на карте через QGIS и CoGIS Portal.
Flask-приложение и HTTP-API удалены: локальный просмотр — в QGIS, публикация —
в CoGIS.

## Текущий статус (02.12.2026)

- В базе 66 магазинов: МодаМакс — 24, ЭкономСити — 20, Адзенне — 12,
  Мегахенд — 5, Happy Hand — 3, Э-Класс — 1, the ШМОТКИ — 1.
  У Happy Hand, Э-Класс и the ШМОТКИ пока только точки, без сбора акций.
- Сбор и обновление выполняются **внутри PostgreSQL**: PL/Python-функции
  (`py.*`) качают и разбирают страницы, PL/pgSQL (`ingest.*`) пишет данные.
  Точка входа — `CALL ingest.run_all('cron')`.
- Схемы: `catalog` — справочники и данные, `ingest` — журнал прогонов,
  снапшоты HTML и промежуточная витрина, `py` — PL/Python. Рабочая таблица
  осталась `public.shops`, чтобы не ломать QGIS.
- Вместо удаления используется деактивация (`is_active`), история изменений
  хранится в `catalog.shop_changes`, журнал прогонов — в `ingest.parse_runs`.
- Геокодинг ручной: точки без координат попадают в `catalog.geocode_queue`,
  выгрузка/загрузка CSV — `scripts/geocode_export.py` и
  `scripts/geocode_import.py`.
- Предложения по датам: `catalog.shop_offers` (403 записи на 02.12.2026).
  Адзенне — календарь на месяц, МодаМакс — сегодня + события, Мегахенд —
  календарь на 3 недели, ЭкономСити — только сегодня.
- Аналитика: `catalog.nearest_shops` и `catalog.microdistrict_scores`;
  37 центров микрорайонов OSM в `catalog.microdistricts`.
- QGIS-проект пересобран: 66 объектов, 7 сетей с SVG-иконками, подписи
  окрашены по выгодности и видны при масштабе крупнее 1:100000.
- PostgreSQL 18.3 + PostGIS 3.7.0, PL/Python работает на Python 3.13,
  `beautifulsoup4` лежит в `py313_libs/` (в git не попадает).

## Стек

- PostgreSQL 18 + PostGIS 3.7 + PL/Python (Python 3.13, `beautifulsoup4`)
- QGIS 3.42
- CoGIS Server/Portal (свой развёрнутый сервер)
- Python 3.10 + `venv/` — только для служебных скриптов (psycopg, dotenv)

## Структура

| Путь | Назначение |
|---|---|
| `sql/` | Миграции схемы и PL/Python-логики (применяются по порядку) |
| `scripts/apply_sql.ps1` | Применение миграций к базе |
| `scripts/install_plpython_deps.ps1` | Установка `beautifulsoup4` для Python 3.13 |
| `scripts/run_ingest.ps1` | Запуск сбора (`CALL ingest.run_all`) с логом в `logs/` |
| `scripts/geocode_export.py` | Выгрузка очереди ручного геокодинга в CSV |
| `scripts/geocode_import.py` | Загрузка координат из CSV в рабочую таблицу |
| `scripts/import_microdistricts.py` | Импорт центров микрорайонов |
| `data/minsk_microdistricts.geojson` | 37 центров микрорайонов Минска (OSM, ODbL) |
| `db.py` | Подключение к PostgreSQL из `DATABASE_URL` |
| `migrate_sqlite_to_pg.py` | Перенос данных из `shops.db` в PostgreSQL |
| `POSTGRES.md` | Шпаргалка по PostgreSQL, PostGIS, ролям и дампам |
| `AGENTS.md` | Контекст проекта: состояние, модель данных, правила, план этапов |
| `qgis/` | QGIS-проект, стиль `.qml`, SVG-иконки `icons/*.svg`, сборка |
| `py313_libs/` | Зависимости PL/Python (в git не попадает) |
| `logs/` | Текстовые логи запусков (в git не попадает) |
| `backups/` | Локальные дампы БД (игнорируются git) |
| `scraper.py`, `database.py` | **Устарели**: старый файловый сбор, оставлены как архив |

Планируемые каталоги: страница документации CSV в CoGIS Portal, тесты.

## Настройка

1. Установить зависимости:

   ```powershell
   .\venv\Scripts\python.exe -m pip install -r requirements.txt
   ```

2. Скопировать `.env.example` в `.env` и при необходимости изменить `DATABASE_URL`.

3. Убедиться, что служба PostgreSQL запущена:

   ```powershell
   Get-Service postgresql-x64-18
   Start-Service postgresql-x64-18   # от администратора, если остановлена
   ```

4. Установить зависимости PL/Python (Python 3.13 — под него собран PostgreSQL 18):

   ```powershell
   powershell -NoProfile -File scripts\install_plpython_deps.ps1
   ```

5. Применить миграции (создаст схемы, таблицы, функции и заполнит новые поля):

   ```powershell
   powershell -NoProfile -File scripts\apply_sql.ps1
   ```

   Скрипт идемпотентен, его можно запускать повторно. Для чистой базы сначала
   выполните `migrate_sqlite_to_pg.py` или восстановите дамп, затем миграции.

## Обновление данных с сайтов

```powershell
powershell -NoProfile -File scripts\run_ingest.ps1
```

Или напрямую:

```sql
CALL ingest.run_all('manual'::text);   -- 'cron' для расписания
```

Что происходит: по каждой сети скачивается страница, HTML сохраняется в
`ingest.raw_pages`, разбор идёт в `ingest.staged_offers`, затем
`ingest.apply_source` делает upsert в `public.shops`, пишет историю в
`catalog.shop_changes` и только при полной выдаче деактивирует пропавшие точки.
Сети изолированы: сбой одной не затрагивает остальные и не удаляет данные.

Проверка состояния:

```sql
SELECT * FROM ingest.health();
SELECT * FROM public.v_last_runs;
SELECT ingest.fingerprint();          -- отпечаток активного набора
SELECT * FROM ingest.parse_events ORDER BY ts DESC LIMIT 20;
```

Текстовый лог запуска дополнительно пишется в `logs/ingest_*.log`.

### Расписание

`pg_cron` в Windows-сборке отсутствует. Расписание будет настроено через cron
на облачной VM после переноса базы; Планировщик задач Windows не используем.
Локально сбор запускается вручную командой выше.

## Ручной геокодинг новых точек

Новые магазины без координат не теряются: они вставляются с
`needs_geocode = true` и попадают в `catalog.geocode_queue`.

```powershell
# 1. выгрузить очередь в CSV (разделитель «;», UTF-8)
.\venv\Scripts\python.exe scripts\geocode_export.py

# 2. заполнить lat/lon в exports\geocode_queue.csv

# 3. проверить и загрузить
.\venv\Scripts\python.exe scripts\geocode_import.py --file exports\geocode_queue.csv --dry-run
.\venv\Scripts\python.exe scripts\geocode_import.py --file exports\geocode_queue.csv
```

Импорт проверяет диапазон координат (Беларусь), пишет историю в
`catalog.shop_changes` и снимает точку с `needs_geocode`.

## Предложения по дням

Каждая сеть отдаёт свой горизонт данных:

- **Адзенне** — календарь на месяц: проценты, цены, `NEW!`, день сеньора;
- **МодаМакс** — цена на сегодня и дни «Новый товар» / «Люкс» на неделю;
- **Мегахенд** — календарь на 3-недельный цикл: проценты и цены;
- **ЭкономСити** — только сегодняшнее предложение;
- **Happy Hand**, **Э-Класс**, **the ШМОТКИ** — пока только точки без акций.

Всё хранится в `catalog.shop_offers` (`shop_id`, `offer_date`, `kind`, `title`,
`discount`, `color`). Запросы для приложения:

```sql
SELECT * FROM public.v_offer_dates;                 -- даты на 7 дней
SELECT * FROM catalog.offers_on(current_date + 1);  -- предложения на завтра
SELECT * FROM public.v_offers_7d;                   -- всё на неделю
```

`kind`: `percent`, `price`, `price_per_kg`, `new_goods`, `lux`, `senior`,
`weekend`, `other`.

## Аналитика

Ближайшие магазины к точке:

```sql
SELECT * FROM catalog.nearest_shops(27.560, 53.900, 1000, 5);
-- lon, lat, радиус (м), сколько вернуть, если в радиусе пусто
```

Возвращает все магазины в радиусе 1000 м; если их нет — 5 ближайших
с предложениями. Для будущей даты добавьте аргумент:
`catalog.nearest_shops(27.560, 53.900, 1000, 5, current_date + 1)`.

Микрорайоны:

- `data/minsk_microdistricts.geojson` — 37 центров из OpenStreetMap;
- `scripts/import_microdistricts.py` — импорт в `catalog.microdistricts`;
- `catalog.nearest_microdistrict(lon, lat)` — ближайший микрорайон;
- `catalog.microdistrict_scores(date)` — магазины (`shops`), уникальные адреса
  (`locations`), green/orange/red/gray, оценка, лучший процент, список сетей.
  Формула «топ-3»: 50% средний вес трёх лучших адресов + 35% число адресов
  с предложением (до 5) + 15% средний вес всех адресов. Дубли адресов между
  сетями считаются один раз, расстояние в оценку не входит.

Официальных полигонов микрорайонов в открытых данных нет, поэтому
принадлежность определяется по ближайшему центру. Для продакшна лучше
заменить на официальные полигоны (Мингорисполком / НКА / лицензия 2ГИС).

## Стили QGIS

- SVG-иконки сетей: `qgis/icons/modamax.svg`, `econom.svg`, `adzenne.svg`;
- подпись окрашивается по полю `color` (green / orange / red / gray),
  жирная, с белой обводкой;
- подписи видны только при масштабе крупнее 1:100000.

## Работа в QGIS

Локальный проект уже собран: `qgis/secondhand_local.qgz` (слой `public.shops`
с фильтром `is_active AND geom IS NOT NULL`, SVG-иконки сетей, цветные
подписи, алиасы, attribution). Подробности и пересборка — в `qgis/README.md`:

```powershell
& 'C:\Program Files\QGIS 3.42.3\bin\python-qgis.bat' qgis\build_project.py
```

Пароль в проект не записывается: учётные данные хранятся в профиле QGIS
(auth-конфиг), иначе QGIS спросит пароль при открытии.

Ручная настройка, если понадобится с нуля:

1. Подключиться к PostgreSQL: `localhost`, порт `5432`, база `secondhand_map`,
   схема `public`.
2. Добавить слой `public.shops` (геометрия `geom`, SRID 4326).
3. Настроить стили: иконки по сетям, цвет по полю `color`, подписи,
   display name и русские алиасы полей.
4. Сохранить проект в `qgis/secondhand_local.qgz`.

Для веб-публикации проект удобнее держать в EPSG:3857, данные при этом
остаются в 4326. В атрибуции указать OpenStreetMap и Nominatim: геокодирование
выполнено по данным OSM.

## Публикация в CoGIS

1. Сделать дамп локальной базы и развернуть его на VM рядом с CoGIS Server.
2. Переписать в QGIS-проекте подключение к прод-базе.
3. Загрузить QGS/QGZ в CoGIS Server Manager.
4. Собрать приложение в CoGIS Portal: карта, фильтры, карточки объектов.

## Импорт CSV (план)

Импорт нужен для добавления новых магазинов вручную. Формат: UTF-8,
разделитель `;`, множественные значения в ячейке — через `|`.
Обязательные поля — `shop_name`, `address`; координаты можно не указывать,
тогда выполняется геокодинг. Скрипт будет поддерживать `--dry-run` и отчёт
по строкам. Описание формата планируется разместить на странице документации
рядом с приложением в CoGIS Portal.

## Дамп и восстановление

```powershell
$url = (Get-Content .env | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1) -split '=', 2 | Select-Object -Last 1

# дамп с PostGIS и геометрией
& 'F:\PostgreSQL\18\bin\pg_dump.exe' $url -Fc --no-owner --no-privileges -f backups/secondhand_map.dump

# восстановление на другой машине
& 'F:\PostgreSQL\18\bin\pg_restore.exe' -h <host> -p 5432 -U postgres `
    -d secondhand_map --no-owner --no-privileges backups/secondhand_map.dump
```

Подробнее — в `POSTGRES.md`.
