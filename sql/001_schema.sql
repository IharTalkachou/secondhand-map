-- 001_schema.sql
-- Базовая схема сбора данных: реестр источников, журнал прогонов,
-- снапшоты HTML, промежуточная витрина и расширение public.shops.
-- Скрипт идемпотентен: его можно применять повторно.

CREATE EXTENSION IF NOT EXISTS plpython3u;

CREATE SCHEMA IF NOT EXISTS catalog;   -- справочники и данные
CREATE SCHEMA IF NOT EXISTS ingest;    -- журнал и промежуточные таблицы
CREATE SCHEMA IF NOT EXISTS py;        -- PL/Python-функции

-- Реестр сетей-источников
CREATE TABLE IF NOT EXISTS catalog.shop_sources (
    id          integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    code        text NOT NULL UNIQUE,
    name        text NOT NULL,
    base_url    text NOT NULL,
    enabled     boolean NOT NULL DEFAULT true,
    min_rows    integer NOT NULL DEFAULT 1,
    last_ok_at  timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now()
);

INSERT INTO catalog.shop_sources (code, name, base_url, min_rows) VALUES
    ('modamax', 'МодаМакс',   'https://modamax.by/price/minsk', 20),
    ('econom',  'ЭкономСити', 'https://secondhand.by/promos',   15),
    ('adzenne', 'Адзенне',    'https://second-hand.by/kramy',   10)
ON CONFLICT (code) DO NOTHING;

-- Страница с расписанием событий (дни нового товара, люкса и т.п.)
ALTER TABLE catalog.shop_sources
    ADD COLUMN IF NOT EXISTS events_url text;

UPDATE catalog.shop_sources
SET events_url = 'https://modamax.by/shops/minsk'
WHERE code = 'modamax' AND events_url IS NULL;

-- Журнал прогонов
CREATE TABLE IF NOT EXISTS ingest.parse_runs (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    started_at   timestamptz NOT NULL DEFAULT now(),
    finished_at  timestamptz,
    status       text NOT NULL DEFAULT 'running'
                 CHECK (status IN ('running', 'ok', 'partial', 'failed')),
    trigger      text NOT NULL DEFAULT 'manual',
    stats        jsonb NOT NULL DEFAULT '{}'::jsonb,
    error        text
);

CREATE TABLE IF NOT EXISTS ingest.parse_run_sources (
    run_id       bigint NOT NULL REFERENCES ingest.parse_runs(id) ON DELETE CASCADE,
    source_id    integer NOT NULL REFERENCES catalog.shop_sources(id),
    started_at   timestamptz NOT NULL DEFAULT now(),
    finished_at  timestamptz,
    status       text NOT NULL DEFAULT 'running'
                 CHECK (status IN ('running', 'ok', 'partial', 'failed')),
    fetched      integer NOT NULL DEFAULT 0,
    parsed       integer NOT NULL DEFAULT 0,
    skipped      integer NOT NULL DEFAULT 0,
    inserted     integer NOT NULL DEFAULT 0,
    updated      integer NOT NULL DEFAULT 0,
    deactivated  integer NOT NULL DEFAULT 0,
    error        text,
    PRIMARY KEY (run_id, source_id)
);

CREATE TABLE IF NOT EXISTS ingest.parse_events (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id       bigint REFERENCES ingest.parse_runs(id) ON DELETE CASCADE,
    ts           timestamptz NOT NULL DEFAULT now(),
    level        text NOT NULL DEFAULT 'info'
                 CHECK (level IN ('debug', 'info', 'warn', 'error')),
    source_code  text,
    url          text,
    message      text NOT NULL
);

CREATE INDEX IF NOT EXISTS parse_events_run_idx
    ON ingest.parse_events (run_id, ts);

-- Снапшоты скачанных страниц: позволяют перепроверить прогон
CREATE TABLE IF NOT EXISTS ingest.raw_pages (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id        bigint REFERENCES ingest.parse_runs(id) ON DELETE CASCADE,
    source_id     integer REFERENCES catalog.shop_sources(id),
    url           text NOT NULL,
    http_status   integer,
    content_hash  text,
    body          text,
    fetched_at    timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS raw_pages_run_idx
    ON ingest.raw_pages (run_id);
CREATE INDEX IF NOT EXISTS raw_pages_source_idx
    ON ingest.raw_pages (source_id, fetched_at DESC);

-- Промежуточная витрина разобранных предложений
CREATE TABLE IF NOT EXISTS ingest.staged_offers (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id           bigint NOT NULL REFERENCES ingest.parse_runs(id) ON DELETE CASCADE,
    source_id        integer NOT NULL REFERENCES catalog.shop_sources(id),
    external_id      text,
    shop_name        text NOT NULL,
    address          text NOT NULL,
    address_norm     text,
    city             text,
    discount         text,
    color            text,
    discount_kind    text,
    discount_value   numeric(10, 2),
    discount_percent numeric(5, 2),
    source_url       text,
    is_valid         boolean NOT NULL DEFAULT true,
    reject_reason    text,
    raw              jsonb,
    created_at       timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS staged_offers_run_idx
    ON ingest.staged_offers (run_id, source_id);
CREATE INDEX IF NOT EXISTS staged_offers_norm_idx
    ON ingest.staged_offers (run_id, source_id, address_norm);

-- История изменений карточек
CREATE TABLE IF NOT EXISTS catalog.shop_changes (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    shop_id     bigint NOT NULL REFERENCES public.shops(id) ON DELETE CASCADE,
    run_id      bigint REFERENCES ingest.parse_runs(id) ON DELETE SET NULL,
    changed_at  timestamptz NOT NULL DEFAULT now(),
    field       text NOT NULL,
    old_value   text,
    new_value   text
);

CREATE INDEX IF NOT EXISTS shop_changes_shop_idx
    ON catalog.shop_changes (shop_id, changed_at DESC);

-- Ручные координаты: заменяют CORRECTIONS из старого database.py
CREATE TABLE IF NOT EXISTS catalog.geocode_overrides (
    address_norm text PRIMARY KEY,
    lat          double precision NOT NULL,
    lon          double precision NOT NULL,
    note         text,
    created_at   timestamptz NOT NULL DEFAULT now()
);

-- Очередь точек, которым нужен ручной геокодинг
CREATE TABLE IF NOT EXISTS catalog.geocode_queue (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    shop_id      bigint NOT NULL UNIQUE REFERENCES public.shops(id) ON DELETE CASCADE,
    source_code  text,
    shop_name    text,
    address      text,
    address_norm text,
    city         text,
    status       text NOT NULL DEFAULT 'pending'
                 CHECK (status IN ('pending', 'exported', 'done', 'rejected')),
    note         text,
    created_at   timestamptz NOT NULL DEFAULT now(),
    exported_at  timestamptz,
    geocoded_at  timestamptz
);

CREATE INDEX IF NOT EXISTS geocode_queue_status_idx
    ON catalog.geocode_queue (status, created_at);

-- Предложения и события по датам (сегодня, завтра и далее)
CREATE TABLE IF NOT EXISTS catalog.shop_offers (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    shop_id          bigint NOT NULL REFERENCES public.shops(id) ON DELETE CASCADE,
    offer_date       date NOT NULL,
    kind             text NOT NULL DEFAULT 'other',
    title            text NOT NULL,
    discount         text,
    color            text,
    discount_value   numeric(10, 2),
    discount_percent numeric(5, 2),
    source_url       text,
    run_id           bigint REFERENCES ingest.parse_runs(id) ON DELETE SET NULL,
    fetched_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (shop_id, offer_date, kind, title)
);

CREATE INDEX IF NOT EXISTS shop_offers_date_idx
    ON catalog.shop_offers (offer_date, shop_id);
CREATE INDEX IF NOT EXISTS shop_offers_shop_idx
    ON catalog.shop_offers (shop_id, offer_date);

-- Промежуточная витрина предложений по дням
CREATE TABLE IF NOT EXISTS ingest.staged_offers_daily (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id           bigint NOT NULL REFERENCES ingest.parse_runs(id) ON DELETE CASCADE,
    source_id        integer NOT NULL REFERENCES catalog.shop_sources(id),
    address_norm     text NOT NULL,
    offer_date       date NOT NULL,
    kind             text NOT NULL,
    title            text NOT NULL,
    discount         text,
    color            text,
    discount_value   numeric(10, 2),
    discount_percent numeric(5, 2),
    source_url       text,
    created_at       timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS staged_offers_daily_uidx
    ON ingest.staged_offers_daily
       (run_id, source_id, address_norm, offer_date, kind, title);

-- Расширение рабочей таблицы
ALTER TABLE public.shops
    ADD COLUMN IF NOT EXISTS source_id        integer,
    ADD COLUMN IF NOT EXISTS external_id      text,
    ADD COLUMN IF NOT EXISTS address_norm     text,
    ADD COLUMN IF NOT EXISTS city             text,
    ADD COLUMN IF NOT EXISTS discount_kind    text,
    ADD COLUMN IF NOT EXISTS discount_value   numeric(10, 2),
    ADD COLUMN IF NOT EXISTS discount_percent numeric(5, 2),
    ADD COLUMN IF NOT EXISTS is_active        boolean NOT NULL DEFAULT true,
    ADD COLUMN IF NOT EXISTS first_seen_at    timestamptz DEFAULT now(),
    ADD COLUMN IF NOT EXISTS last_seen_at     timestamptz,
    ADD COLUMN IF NOT EXISTS changed_at       timestamptz,
    ADD COLUMN IF NOT EXISTS deactivated_at   timestamptz,
    ADD COLUMN IF NOT EXISTS source_url       text,
    ADD COLUMN IF NOT EXISTS needs_geocode    boolean NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS shops_source_active_idx
    ON public.shops (source_id, is_active);
