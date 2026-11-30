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

Срез на 30.11.2026, после установки PostGIS:

**Сервер:** PostgreSQL 18.3 + PostGIS 3.7.0, кодировка UTF8.

**Базы данных:**

| База | Владелец | Размер |
|---|---|---|
| `postgres` | postgres | 8 MB |
| `secondhand_map` | postgres | 16 MB |

**Схемы:** пользовательская `public` (владелец `pg_database_owner`) плюс системные `pg_catalog`, `information_schema`, `pg_toast`, а также схемы PostGIS (`topology` не устанавливалась).

**Таблицы:** `public.shops` (32 строки) и системные таблицы PostGIS, включая `public.spatial_ref_sys`.

**Структура `shops`:**

| Колонка | Тип | NULL | По умолчанию |
|---|---|---|---|
| `id` | bigint | нет | identity |
| `shop_name` | text | нет | — |
| `address` | text | нет | — |
| `discount` | text | да | — |
| `color` | text | да | — |
| `lat` | double precision | да | — |
| `lon` | double precision | да | — |
| `updated_at` | timestamp with time zone | нет | `CURRENT_TIMESTAMP` |
| `geom` | geometry(Point, 4326) | да | вычисляется из `lon`/`lat` |

`geom` — генерируемая колонка:

```sql
ST_SetSRID(ST_MakePoint(lon, lat), 4326)
```

**Индексы:** `shops_pkey` по `id`, уникальный `shops_shop_name_address_key` по `(shop_name, address)`, GiST-индекс `shops_geom_gix` по `geom`.

**Данные по сетям:** ЭкономСити — 19, Адзенне — 13. У всех 32 строк заполнена `geom`.

**Роли:** 17 всего. Входить может только `postgres` (суперпользователь). Остальные 16 — встроенные служебные роли PostgreSQL (`pg_monitor`, `pg_read_all_data`, `pg_write_all_data` и т.п.), у них нет права входа.

**Членство:** `pg_monitor` включает `pg_read_all_settings`, `pg_read_all_stats`, `pg_stat_scan_tables`.

**Расширения:** `plpgsql` 1.0 (по умолчанию) и `postgis` 3.7.0.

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
GRANT USAGE ON SCHEMA public TO cogis_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO cogis_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT SELECT ON TABLES TO cogis_ro;
```

Для парсера — чтение и запись:

```sql
CREATE ROLE parser LOGIN PASSWORD 'надёжный_пароль';
GRANT CONNECT ON DATABASE secondhand_map TO parser;
GRANT USAGE, CREATE ON SCHEMA public TO parser;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO parser;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO parser;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO parser;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO parser;
```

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
