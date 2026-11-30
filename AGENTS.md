# AGENTS.md — контекст проекта

## Роль ассистента

Ты помощник по разработке проекта **«Карта секонд-хендов Беларуси»**.
Проект собирает магазины second-hand, их адреса, текущие скидки и цветовой
индикатор выгодности предложения, хранит данные в PostgreSQL/PostGIS и
публикует их на карте через QGIS и CoGIS Portal.

Общение с пользователем — на русском. Комментарии в коде и тексты интерфейса
тоже на русском. Стиль кода — простой, читаемый, с docstring/комментариями,
как в существующих файлах.

## Текущее состояние (30.11.2026)

- **Flask-приложение удалено.** `app.py` и `templates/map.html` больше нет,
  HTTP-API не используется. Локальный просмотр данных — в QGIS.
- Целевой контур публикации: **PostgreSQL/PostGIS → QGIS-проект → CoGIS Server
  → CoGIS Portal → CoGIS Mobile**.
- Локальная PostgreSQL 18.3, база `secondhand_map`, таблица `public.shops`.
- Установлен **PostGIS 3.7.0**. У таблицы `shops` есть вычисляемая колонка
  `geom geometry(Point, 4326)` и GiST-индекс `shops_geom_gix`.
- В базе **32 магазина**:
  - ЭкономСити — 19;
  - Адзенне — 13.
- Парсер МодаМакс в коде есть, но данных этой сети в базе сейчас **нет**.
- QGIS 3.42.3 установлен. Локальный проект собран: `qgis/secondhand_local.qgz`
  (слой `public.shops`, стиль, подписи, алиасы, attribution OSM), стиль отдельно
  в `qgis/secondhand_shops.qml`, пересборка — `qgis/build_project.py`
  (PyQGIS, пароль в проект не попадает). Публикация в CoGIS ещё не сделана.
- Есть свой **CoGIS Server/Portal** с доступом к Manager и конструктору.
  Продакшн-база будет на одной инфраструктуре с CoGIS, обновление — по cron.
  Развёртывание на VM отложено до завершения локальных работ: сначала нужно
  рабочее обновление данных (Этап D), импорт CSV (Этап C) и дополнительные
  атрибуты объектов (Этап B).
- Дамп базы с PostGIS и `geom`: `backups/secondhand_map_2026-11-30.dump`.
  Каталог `backups/` и файлы `*.dump` исключены из git.
- Блок аналитики (диаграмма Вороного, `analytics.py`, `/api/voronoi`)
  **удалён по решению пользователя**. Не возвращать его без явной просьбы.
- Старая SQLite `shops.db` сохранена как архив и источник для миграции.
- Портативный кластер `.pg/` больше не используется: работает системная служба
  PostgreSQL. Папку можно удалить, когда пользователь подтвердит.

## Стек и окружение

- Windows, Python 3.10, виртуальное окружение `venv/`.
- psycopg 3.3.9, python-dotenv, BeautifulSoup, cloudscraper, curl_cffi, geopy.
- PostgreSQL 18.3 + PostGIS 3.7.0: `F:\PostgreSQL\18`, порт `5432`,
  служба `postgresql-x64-18` (запускается автоматически).
- База: `secondhand_map`, суперпользователь `postgres`.
- QGIS 3.42.3: `C:\Program Files\QGIS 3.42.3`.
- CoGIS Server/Portal — отдельный развёрнутый сервер, доступ через веб.
- Строка подключения и пароль — в `.env` (в git не попадает). Не выводить пароль
  в ответах и не коммитить `.env`.
- `psql`: `F:\PostgreSQL\18\bin\psql.exe`.

## Целевая архитектура

```
scraper.py (3 сети)
      ↓
database.py / cron на VM
      ↓
PostgreSQL 18 + PostGIS: shops (+ geom, is_active, история)
      ↓
QGIS-проект .qgz: иконки, цвета, подписи, display name, алиасы полей
      ↓
CoGIS Server: картографический сервис (WMS/WFS/REST, опц. тайлы)
      ↓
CoGIS Portal: карта, фильтры, карточки объектов
      ↓
CoGIS Mobile
```

Дополнительно: импорт новых магазинов из CSV через Python-скрипт; страница
документации рядом с приложением в CoGIS Portal с описанием формата CSV.

## Карта проекта

| Путь | Назначение |
|---|---|
| `scraper.py` | Парсеры трёх сетей: МодаМакс (`curl_cffi`), ЭкономСити (`cloudscraper`), Адзенне (обход ссылок магазинов). Плюс `get_profit_color()` — логика цвета по цене/скидке. |
| `database.py` | Схема PostgreSQL (`init_db`), геокодинг адресов через Nominatim с ручными правками `CORRECTIONS`, синхронизация спарсенных данных (`save_to_db`: update/insert/delete). Точка входа для обновления данных. |
| `db.py` | Подключение к PostgreSQL через `DATABASE_URL`, автосоздание базы (`ensure_database`). |
| `migrate_sqlite_to_pg.py` | Одноразовый идемпотентный перенос данных из `shops.db` в PostgreSQL. |
| `POSTGRES.md` | Шпаргалка по PostgreSQL: подключение, SQL, PostGIS, роли, дампы и восстановление. |
| `README.md` | Краткое описание проекта, установка, запуск, текущий контур. |
| `requirements.txt` | Прямые зависимости проекта с закреплёнными версиями (без Flask). |
| `.env.example` | Шаблон `DATABASE_URL`. |
| `.env` | Реальная строка подключения (игнорируется git). |
| `.gitignore` | Исключает `venv/`, `.venv/`, `__pycache__/`, `shops.db`, `.env`, `.pg/`, `backups/`, `*.dump`. |
| `shops.db` | Старая SQLite-база (32 строки). Архив/источник миграции, приложением не используется. |
| `.pg/` | Портативный PostgreSQL 18, который использовался до установки системной службы. Не нужен для работы. |
| `backups/` | Локальные дампы БД, в git не попадают. |
| `Дорожная карта проекта.docx` | План развития проекта и заметки по аналитическим фичам на будущее. |
| `venv/`, `__pycache__/` | Служебные каталоги, не редактировать. |
| `qgis/` | QGIS-проект `secondhand_local.qgz`, стиль `secondhand_shops.qml`, превью и скрипт сборки `build_project.py`. |
| `scripts/` (план) | Импорт CSV, служебные скрипты обновления и бэкапа. |
| `sql/` (план) | Миграции схемы: геометрия, контакты, часы, фото. |

## Модель данных

Текущая таблица `public.shops`:

| Колонка | Тип | Примечание |
|---|---|---|
| `id` | bigint identity | PK |
| `shop_name` | text NOT NULL | название сети |
| `address` | text NOT NULL | адрес |
| `discount` | text | текст акции |
| `color` | text | `green` / `orange` / `red` / `gray` |
| `lat` | double precision | широта |
| `lon` | double precision | долгота |
| `updated_at` | timestamptz | `CURRENT_TIMESTAMP` |
| `geom` | geometry(Point, 4326) | вычисляется из `lon`/`lat`, GiST-индекс |

Ограничение: `UNIQUE (shop_name, address)`.

Запланированные поля: `city`, `source_url`, `checked_at`, `changed_at`,
`is_active`, `deactivated_at`, `discount_percent`, `first_seen_at`.

Запланированные дочерние таблицы (множественные значения, отношения QGIS → CoGIS):

- `shop_contacts` — телефоны, email, сайт, соцсети; тип и значение;
- `shop_hours` — день недели, открытие/закрытие, выходной, примечание;
- `shop_photos` — URL фото, подпись, порядок, основное.

## Поток данных

```
scraper.py (3 сайта)
      ↓ список {shop_name, address, discount, color}
database.save_to_db()
      ↓ дедупликация пар (shop_name, address)
      ↓ геокодинг новых адресов (Nominatim + CORRECTIONS)
PostgreSQL: secondhand_map.public.shops (+ geom)
      ↓
QGIS  →  .qgz  →  CoGIS Server  →  CoGIS Portal / Mobile
```

Импорт CSV (план): `shops_import.csv` → Python-скрипт → проверка → upsert в БД.
Экспорт не требуется на текущем этапе.

## API

HTTP-API больше нет: Flask удалён. Данные отдаются QGIS/CoGIS напрямую из
PostgreSQL/PostGIS. Не возвращать Flask и `/api/shops` без явной просьбы.

## Основные команды

```powershell
# обновление данных с сайтов (парсинг + запись в PostgreSQL)
.\venv\Scripts\python.exe database.py

# перенос из shops.db (создаст БД и таблицу при необходимости)
.\venv\Scripts\python.exe migrate_sqlite_to_pg.py

# пересобрать QGIS-проект (PyQGIS, пароль в проект не пишется)
& 'C:\Program Files\QGIS 3.42.3\bin\python-qgis.bat' qgis\build_project.py

# подключиться к базе
$url = (Get-Content .env | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1) -split '=', 2 | Select-Object -Last 1
& 'F:\PostgreSQL\18\bin\psql.exe' $url

# дамп с геометрией
& 'F:\PostgreSQL\18\bin\pg_dump.exe' $url -Fc --no-owner --no-privileges -f backups/secondhand_map.dump

# проверить службу PostgreSQL
Get-Service postgresql-x64-18

# проверить PostGIS и геометрию
& 'F:\PostgreSQL\18\bin\psql.exe' $url -c "SELECT postgis_full_version(); SELECT count(*), count(geom) FROM shops;"
```

## Правила работы

1. Запускать Python только из `venv\Scripts\python.exe`.
2. Перед изменениями смотреть `git status` — в рабочем дереве могут быть
   незакоммиченные правки пользователя, их нельзя затирать.
3. Не коммитить `.env`, `.pg/`, `shops.db`, `venv/`, `backups/`, `*.dump`.
4. Не добавлять аналитику/Вороного без явной просьбы.
5. В `scraper.py` есть обход битой системной переменной `CURL_CA_BUNDLE`
   (подмена на `certifi`), не удалять его: иначе `requests`/`cloudscraper`
   падают с ошибкой TLS.
6. Пароль PostgreSQL не выводить в чат и не хардкодить в файлах.
7. После изменений в коде проверять `py_compile`. После изменений схемы —
   проверять данные запросом к `shops` и наличие `geom`.
8. Не удалять расширение PostGIS и вычисляемую колонку `geom`: на них
   завязаны QGIS и CoGIS.
9. Не возвращать Flask/Leaflet без явной просьбы: production-витрина — CoGIS.
10. Для публичного интерфейса указывать, что геокодирование выполнено по
    данным OSM (Nominatim).

## Известные проблемы и технический долг

1. **Опасная логика удаления.** `save_to_db()` удаляет из БД все пары, которых
   нет в текущей выдаче парсера. Если одна сеть временно недоступна и вернула
   пустой список, все её магазины будут удалены. Исправить до запуска по cron:
   деактивировать только сети, которые в этом запуске реально отдали данные.
2. **МодаМакс не попадает в базу** — парсер есть, но результат пустой;
   вероятно, изменилась вёрстка или сайт блокирует запросы.
3. Nominatim ограничивает частоту запросов; для новых адресов используется
   `time.sleep(1)` и ручные координаты в `CORRECTIONS`.
4. ЭкономСити склеивает адреса и скидки по индексу — при расхождении списков
   данные могут «съехать».
5. У Адзенне не проверяется `today_cell is None` перед `get()`; ошибка ловится
   общим `except`, и магазин молча теряется.
6. Нет тестов и CI.
7. Периодический запуск и cron на VM ещё не настроены.
8. Контакты, часы работы и фото магазинов пока не собираются.
9. Импорт CSV и страница документации в CoGIS Portal ещё не сделаны.
10. QGIS-проект, публикация в CoGIS и приложение в Portal ещё не сделаны.
11. `updated_at` меняется при каждом запуске парсера; после добавления
    `checked_at`/`changed_at` разделить «проверено» и «изменено».

## План развития (принятые этапы)

### Этап A. Быстрый пилот на локальной машине

1. PostGIS установлен, `geom` и GiST-индекс созданы.
2. Подключить QGIS к PostgreSQL, добавить слой `shops`. — **сделано**
   (`qgis/build_project.py`, слой из `public.shops`).
3. Стилизация: иконки по сетям, цвет по `color`, подписи, display name,
   русские алиасы полей, метаданные и attribution OSM/Nominatim. — **сделано**.
4. Сохранить `qgis/secondhand_local.qgz`. — **сделано** (плюс стиль
   `qgis/secondhand_shops.qml` и превью `qgis/preview_points.png`).
5. После завершения локальной работы — дамп БД, развернуть на VM, переписать
   подключение в проекте, загрузить QGS в CoGIS Server.
6. Собрать приложение в CoGIS Portal: карта, фильтры, карточки.

### Этап B. Модель под карточки

Дочерние таблицы `shop_contacts`, `shop_hours`, `shop_photos`; поля `city`,
`source_url`, `checked_at`, `changed_at`, `is_active`, `discount_percent`,
`first_seen_at`. Отношения QGIS → CoGIS для карточек. Фото хранить на сервере.

### Этап C. Импорт CSV

Только импорт новых магазинов. Формат CSV (UTF-8, разделитель `;`, списки
через `|`) и правила валидации описать на странице документации рядом с
приложением в CoGIS Portal. Скрипт: `--dry-run`, отчёт по строкам,
геокодинг при отсутствии координат, upsert по `(shop_name, address)`.

### Этап D. Надёжный сбор данных

Исправить удаление, изолировать парсеры, добавить `parse_runs` и логи,
починить или исключить МодаМакс, кеш геокодинга, advisory lock, сбор
контактов/часов/фото со страниц магазинов.

### Этап E. Перенос на VM и cron

PostgreSQL + PostGIS на VM рядом с CoGIS, `pg_dump`/`pg_restore`, роли
`parser` (запись) и `cogis_ro` (чтение), cron, бэкапы, health-check,
переключение QGIS-проекта на прод-БД и перепубликация.

### Этап F. QA и документация

Проверка 32 точек, стилей, карточек, фильтров и мобильной версии; сценарий
отказа сети; обновление `README.md`, `POSTGRES.md`, `AGENTS.md`; runbook;
тесты и CI.

## В начале новой сессии

1. Прочитать этот файл.
2. Проверить `git status` и что служба PostgreSQL запущена.
3. Проверить данные и PostGIS:
   `SELECT shop_name, count(*) FROM shops GROUP BY shop_name;`
   `SELECT count(*), count(geom) FROM shops;`
4. Уточнить у пользователя задачу и не менять поведение, о котором не просили.
