# PostgreSQL: шпаргалка по терминалу

Настройки этой машины:

- сервер: `F:\PostgreSQL\18`, порт `5432`
- база проекта: `secondhand_map`
- суперпользователь: `postgres`
- пароль и строка подключения: в `.env` (файл в git не попадает)

## 1. Подключение

Удобнее подключаться строкой из `.env` — пароль не нужно вводить и он не остаётся в истории команд:

```powershell
$url = (Get-Content .env | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1) -split '=', 2 | Select-Object -Last 1
& 'F:\PostgreSQL\18\bin\psql.exe' $url
```

Если `psql` уже в `PATH` (или добавлен на сессию `$env:Path += ';F:\PostgreSQL\18\bin'`), достаточно:

```powershell
psql $url
```

Альтернатива — отдельные параметры и пароль в переменной окружения:

```powershell
$env:PGPASSWORD = 'пароль_из_.env'
psql -h localhost -p 5432 -U postgres -d secondhand_map
```

Кириллица в Windows-консоли:

```powershell
chcp 65001
$env:PGCLIENTENCODING = 'UTF8'
```

Внутри `psql`:

- `\conninfo` — к какой базе и под каким пользователем вы подключены
- `\q` — выйти
- `\?` — справка по мета-командам
- `\h SELECT` — справка по SQL

Разовый запрос без входа в интерактивный режим:

```powershell
psql $url -c "SELECT count(*) FROM shops;"
```

## 2. Мета-команды psql

| Команда | Что показывает |
|---|---|
| `\l` | список баз данных |
| `\l+` | базы с размерами и настройками |
| `\c secondhand_map` | переключиться на другую базу |
| `\dn` | схемы |
| `\dn+` | схемы с владельцами и правами |
| `\dt` | таблицы в текущей схеме (`search_path`) |
| `\dt *.*` | таблицы во всех схемах |
| `\d shops` | структура таблицы `shops` |
| `\d+ shops` | структура + размеры и описание |
| `\di` | индексы |
| `\ds` | последовательности |
| `\dv` | представления |
| `\df` | функции |
| `\du` | роли и пользователи |
| `\dg` | роли и их членство |
| `\dp shops` или `\z shops` | права доступа к таблице |
| `\dx` | установленные расширения |
| `\x` | включить/выключить вертикальный вывод широких строк |
| `\timing` | показывать время выполнения запросов |
| `\watch 5` | повторять последний запрос каждые 5 секунд |

Важно: `\dt` без аргументов смотрит только в `search_path`. Чтобы увидеть всё, используйте `\dt *.*`.

## 3. SQL-запросы

### Базы данных

```sql
SELECT datname,
       pg_get_userbyid(datdba) AS owner,
       pg_encoding_to_char(encoding) AS encoding,
       pg_size_pretty(pg_database_size(datname)) AS size
FROM pg_database
WHERE NOT datistemplate
ORDER BY datname;
```

### Схемы

```sql
SELECT nspname AS schema,
       pg_get_userbyid(nspowner) AS owner
FROM pg_namespace
WHERE nspname NOT LIKE 'pg_%'
  AND nspname <> 'information_schema'
ORDER BY 1;
```

### Таблицы

```sql
SELECT schemaname,
       tablename,
       tableowner,
       pg_size_pretty(pg_total_relation_size(format('%I.%I', schemaname, tablename))) AS size
FROM pg_tables
WHERE schemaname NOT IN ('pg_catalog', 'information_schema')
ORDER BY 1, 2;
```

### Колонки таблицы

```sql
SELECT ordinal_position AS pos,
       column_name,
       data_type,
       is_nullable,
       column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'shops'
ORDER BY ordinal_position;
```

### Индексы и ограничения

```sql
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'public'
ORDER BY indexname;

SELECT conname,
       contype,
       pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.shops'::regclass;
```

### Пользователи и роли

В PostgreSQL пользователь — это роль с правом входа (`LOGIN`), отдельной сущности «пользователь» нет.

```sql
-- все роли
SELECT rolname, rolsuper, rolcreaterole, rolcreatedb,
       rolcanlogin, rolreplication, rolconnlimit
FROM pg_roles
ORDER BY rolname;

-- только те, кто может подключаться
SELECT rolname, rolsuper, rolcreatedb, rolvaliduntil
FROM pg_roles
WHERE rolcanlogin
ORDER BY rolname;

-- членство в ролях
SELECT r.rolname AS granted_role,
       m.rolname AS member
FROM pg_auth_members am
JOIN pg_roles r ON r.oid = am.roleid
JOIN pg_roles m ON m.oid = am.member
ORDER BY 1, 2;
```

### Права на таблицы

```sql
SELECT grantee, privilege_type
FROM information_schema.role_table_grants
WHERE table_schema = 'public'
  AND table_name = 'shops'
ORDER BY grantee, privilege_type;
```

### Размеры

```sql
SELECT pg_size_pretty(pg_database_size(current_database())) AS db_size;
SELECT pg_size_pretty(pg_total_relation_size('public.shops')) AS shops_size;
```

### Текущее подключение и версия

```sql
SELECT current_database(), current_user,
       inet_server_addr(), inet_server_port();
SHOW search_path;
SELECT version();
```

### Расширения

```sql
SELECT extname, extversion FROM pg_extension ORDER BY extname;
```

### PostGIS

```sql
SELECT postgis_full_version();

SELECT f_table_schema, f_table_name, f_geometry_column, srid, type
FROM geometry_columns
WHERE f_table_name = 'shops';

SELECT count(*) AS rows, count(geom) AS with_geom FROM shops;
```

## 4. Что сейчас есть в базе

Срез на 02.12.2026.

**Сервер:** PostgreSQL 18.3 + PostGIS 3.7.0 + `plpython3u` (Python 3.13).

**Базы:** `postgres`, `secondhand_map`, тестовая `secondhand_lab`
(её можно удалить: `DROP DATABASE secondhand_lab;`).

**Схемы:**

| Схема | Содержимое |
|---|---|
| `public` | рабочая таблица `shops` (66 строк) и представления `v_*` |
| `catalog` | `shop_sources`, `shop_changes`, `shop_offers`, `microdistricts`, `geocode_overrides`, `geocode_queue` |
| `ingest` | `parse_runs`, `parse_run_sources`, `parse_events`, `raw_pages`, `staged_offers`, `staged_offers_daily` |
| `py` | PL/Python-функции загрузки и разбора |

**Структура `public.shops` (кратко):**

| Колонка | Примечание |
|---|---|
| `id` | PK, identity |
| `source_id` | FK на `catalog.shop_sources` |
| `shop_name`, `address` | как на сайте |
| `address_norm` | нормализованный ключ |
| `city` | канонический город |
| `discount`, `color` | акция и цвет |
| `discount_kind`, `discount_value`, `discount_percent` | структурированная скидка |
| `lat`, `lon` | координаты |
| `geom` | генерируемая `geometry(Point, 4326)` |
| `is_active`, `deactivated_at` | вместо удаления |
| `first_seen_at`, `last_seen_at`, `changed_at`, `updated_at` | время наблюдений и изменений |
| `needs_geocode` | ждёт ручного геокодинга |
| `source_url` | ссылка на источник |

**Индексы:** `shops_pkey` по `id`, уникальный `shops_source_norm_uidx`
по `(source_id, address_norm)`, GiST `shops_geom_gix` по `geom`.

**Данные по сетям:** МодаМакс — 24, ЭкономСити — 20, Адзенне — 12,
Мегахенд — 5, Happy Hand — 3, Э-Класс — 1, the ШМОТКИ — 1.
У всех 66 строк заполнена `geom`.

**Расширения:** `plpgsql`, `postgis`, `plpython3u`.

## 4a. Сбор данных внутри базы

```sql
-- полный прогон
CALL ingest.run_all('manual'::text);

-- состояние источников
SELECT * FROM ingest.health();
SELECT * FROM public.v_last_runs;

-- отпечаток активного набора (для проверки идемпотентности)
SELECT ingest.fingerprint();

-- журнал событий прогона
SELECT * FROM ingest.parse_events ORDER BY ts DESC LIMIT 20;

-- очередь ручного геокодинга
SELECT * FROM public.v_geocode_queue;
```

Запуск из PowerShell с логом в `logs/`:

```powershell
powershell -NoProfile -File scripts\run_ingest.ps1
```

Что важно знать:

- `pg_cron` в Windows-сборке нет. Расписание — cron на облачной VM после
  переноса базы; локально сбор запускается вручную.
- `plpython3u` требует Python 3.13 и `beautifulsoup4` в `py313_libs/`;
  установка — `scripts/install_plpython_deps.ps1`.
- В PL/Python нельзя присваивать переменной с именем аргумента
  (`UnboundLocalError`) — использовать другие имена.
- Снапшоты HTML (`raw_pages`) чистятся через 30 дней, события — через 90,
  прогоны — через 365 (`ingest.cleanup`).
- `CALL ingest.run_all(...)` нельзя выполнять внутри явной транзакции:
  процедура делает `COMMIT` между фазами.
- Сеть, вернувшая неполную выдачу, не деактивирует свои магазины: статус
  прогона становится `partial`, данные остаются.

## 4b. Предложения по датам и аналитика

```sql
-- какие даты заполнены на неделю
SELECT * FROM public.v_offer_dates;

-- предложения на завтра
SELECT * FROM catalog.offers_on(current_date + 1);

-- всё на 7 дней
SELECT * FROM public.v_offers_7d;

-- ближайшие магазины: lon, lat, радиус (м), запасной лимит, дата
SELECT * FROM catalog.nearest_shops(27.560, 53.900, 1000, 5);
SELECT * FROM catalog.nearest_shops(27.560, 53.900, 1000, 5, current_date + 1);

-- микрорайоны: ближайший и оценка
SELECT catalog.nearest_microdistrict(27.560, 53.900);
SELECT * FROM catalog.microdistrict_scores() ORDER BY score DESC;
SELECT * FROM public.v_microdistrict_scores;
```

Таблицы:

- `catalog.shop_offers` — предложения и события по датам
  (`kind`: percent / price / price_per_kg / new_goods / lux / senior /
  weekend / other);
- `catalog.microdistricts` — 37 центров микрорайонов (точки OSM).

`catalog.microdistrict_scores(date)` возвращает `shops` (строки магазинов),
`locations` (уникальные адреса), `offers` (адреса с предложением),
green/orange/red/gray, `score`, `best_percent`, `chains`. Формула «топ-3»:
50% средний вес трёх лучших адресов + 35% число адресов с предложением
(до 5) + 15% средний вес всех адресов. Дубли адресов между сетями считаются
один раз; расстояние в оценку не входит.

Импорт микрорайонов:

```powershell
.\venv\Scripts\python.exe scripts\import_microdistricts.py --dry-run
.\venv\Scripts\python.exe scripts\import_microdistricts.py
```

Важно: микрорайоны — это **центры**, а не полигоны; принадлежность магазина
определяется по ближайшему центру. Для точных границ нужны официальные
полигоны Минска.

## 5. Полезные запросы к shops

```sql
SELECT count(*) FROM shops;

SELECT shop_name, count(*) AS shops
FROM shops
GROUP BY shop_name
ORDER BY shops DESC;

SELECT * FROM shops ORDER BY updated_at DESC LIMIT 10;

SELECT * FROM shops
WHERE lat IS NULL OR lon IS NULL;

SELECT shop_name, address, discount
FROM shops
WHERE color = 'green'
ORDER BY shop_name;
```

## 6. Роли для приложений

Для CoGIS Server — только чтение:

```sql
CREATE ROLE cogis_ro LOGIN PASSWORD 'надёжный_пароль';
GRANT CONNECT ON DATABASE secondhand_map TO cogis_ro;
GRANT USAGE ON SCHEMA public, catalog, ingest TO cogis_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public, catalog, ingest TO cogis_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT SELECT ON TABLES TO cogis_ro;
```

Для запуска сбора — запись в рабочие схемы и execute на функции:

```sql
CREATE ROLE parser LOGIN PASSWORD 'надёжный_пароль';
GRANT CONNECT ON DATABASE secondhand_map TO parser;
GRANT USAGE ON SCHEMA public, catalog, ingest, py TO parser;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public, catalog, ingest TO parser;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public, catalog, ingest TO parser;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA py, ingest TO parser;
GRANT EXECUTE ON ALL PROCEDURES IN SCHEMA ingest TO parser;
ALTER DEFAULT PRIVILEGES IN SCHEMA public, catalog, ingest
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO parser;
ALTER DEFAULT PRIVILEGES IN SCHEMA public, catalog, ingest
    GRANT USAGE, SELECT ON SEQUENCES TO parser;
```

Создавать PL/Python-функции может только суперпользователь: `plpython3u` —
недоверенный язык. Роль `parser` их только выполняет.

Не давать приложениям роль `postgres`. Удалить роль:

```sql
DROP ROLE cogis_ro;
DROP ROLE parser;
```

## 7. Бэкап и восстановление

Дампы складываются в `backups/` и в git не попадают.

```powershell
$url = (Get-Content .env | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1) -split '=', 2 | Select-Object -Last 1

# дамп с PostGIS и геометрией
& 'F:\PostgreSQL\18\bin\pg_dump.exe' $url -Fc --no-owner --no-privileges `
    -f backups/secondhand_map.dump

# проверка содержимого дампа
& 'F:\PostgreSQL\18\bin\pg_restore.exe' --list backups/secondhand_map.dump

# восстановление на другой машине
& 'F:\PostgreSQL\18\bin\pg_restore.exe' -h <host> -p 5432 -U postgres `
    -d secondhand_map --no-owner --no-privileges backups/secondhand_map.dump
```

На целевой машине должен быть установлен PostGIS той же или совместимой
версии: дамп содержит `CREATE EXTENSION postgis`. Восстановление выполнять
суперпользователем, затем отдельно выдать права ролям `parser` и `cogis_ro`.

## 8. Если psql не запускается

- Проверить службу: `Get-Service postgresql-x64-18`
- Запустить от администратора: `Start-Service postgresql-x64-18`
- Проверить порт: `netstat -ano | Select-String ':5432'`
- Скрипты `migrate_sqlite_to_pg.py` и `database.py` создают базу при необходимости.
