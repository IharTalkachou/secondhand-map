# Карта секонд-хендов Беларуси

Проект собирает акции магазинов second-hand, геокодирует адреса, хранит точки
в PostgreSQL/PostGIS и публикует их на карте через QGIS и CoGIS Portal.
Flask-приложение и HTTP-API удалены: локальный просмотр — в QGIS, публикация —
в CoGIS.

## Текущий статус (30.11.2026)

- В базе 32 магазина: ЭкономСити — 19, Адзенне — 13.
- PostgreSQL 18.3 + PostGIS 3.7.0, у таблицы `shops` есть `geom` (Point, 4326)
  и GiST-индекс.
- QGIS 3.42.3 установлен; локальный проект собран — `qgis/secondhand_local.qgz`
  (слой `public.shops`, стиль, подписи, алиасы, attribution OSM), стиль отдельно
  в `qgis/secondhand_shops.qml`, сборка — `qgis/build_project.py`. Публикация
  в CoGIS — следующий этап.
- Дамп базы с геометрией: `backups/secondhand_map_2026-11-30.dump`
  (каталог `backups/` в git не попадает).

## Стек

- Python 3.10, виртуальное окружение `venv/`
- PostgreSQL 18 + PostGIS 3.7 (локальная служба `postgresql-x64-18`)
- QGIS 3.42
- CoGIS Server/Portal (свой развёрнутый сервер)
- psycopg, python-dotenv, BeautifulSoup, cloudscraper, curl_cffi, geopy

## Структура

| Путь | Назначение |
|---|---|
| `scraper.py` | Парсеры МодаМакс, ЭкономСити, Адзенне |
| `database.py` | Схема PostgreSQL, геокодинг, синхронизация данных |
| `db.py` | Подключение к PostgreSQL из `DATABASE_URL` |
| `migrate_sqlite_to_pg.py` | Перенос данных из `shops.db` в PostgreSQL |
| `POSTGRES.md` | Шпаргалка по PostgreSQL, PostGIS, ролям и дампам |
| `AGENTS.md` | Контекст проекта: состояние, модель данных, правила, план этапов |
| `qgis/` | QGIS-проект `secondhand_local.qgz`, стиль `.qml`, скрипт сборки `build_project.py` |
| `backups/` | Локальные дампы БД (игнорируются git) |
| `shops.db` | Старая SQLite-база, архив и источник миграции |

Планируемые каталоги: `scripts/` (импорт CSV, обслуживание), `sql/` (миграции
схемы).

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

4. Создать базу, таблицу и перенести старые данные:

   ```powershell
   .\venv\Scripts\python.exe migrate_sqlite_to_pg.py
   ```

5. Включить PostGIS и геометрию (для новой базы):

   ```sql
   CREATE EXTENSION IF NOT EXISTS postgis;

   ALTER TABLE shops
     ADD COLUMN IF NOT EXISTS geom geometry(Point, 4326)
     GENERATED ALWAYS AS (ST_SetSRID(ST_MakePoint(lon, lat), 4326)) STORED;

   CREATE INDEX IF NOT EXISTS shops_geom_gix ON shops USING GIST (geom);
   ```

## Обновление данных с сайтов

```powershell
.\venv\Scripts\python.exe database.py
```

Перед запуском по расписанию нужно исправить логику удаления в `save_to_db()`
(см. `AGENTS.md`, этап D): сеть, которая вернула пустой список, не должна
удалять свои магазины.

## Работа в QGIS

Локальный проект уже собран: `qgis/secondhand_local.qgz` (слой `public.shops`,
стиль, подписи, алиасы, attribution). Подробности и пересборка — в
`qgis/README.md`:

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
