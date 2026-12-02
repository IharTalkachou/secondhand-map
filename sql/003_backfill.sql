-- 003_backfill.sql
-- Заполнение новых полей для уже существующих строк и включение
-- уникальности по (source_id, address_norm). Идемпотентно.

-- Источник по названию сети
UPDATE public.shops s
SET source_id = src.id
FROM catalog.shop_sources src
WHERE s.source_id IS NULL
  AND src.code = CASE s.shop_name
        WHEN 'МодаМакс'   THEN 'modamax'
        WHEN 'ЭкономСити' THEN 'econom'
        WHEN 'Адзенне'    THEN 'adzenne'
      END;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM public.shops WHERE source_id IS NULL) THEN
        RAISE EXCEPTION 'Не удалось определить источник для части магазинов';
    END IF;
END $$;

-- Нормализованный адрес, город
UPDATE public.shops
SET address_norm = py.normalize_address(address),
    city = py.city_of(address)
WHERE address_norm IS NULL OR city IS NULL;

-- Структурированная скидка
UPDATE public.shops s
SET discount_kind    = x.c->>'kind',
    discount_value   = NULLIF(x.c->>'value', '')::numeric,
    discount_percent = NULLIF(x.c->>'percent', '')::numeric
FROM (
    SELECT id, py.classify_discount(coalesce(discount, '')) AS c
    FROM public.shops
) x
WHERE x.id = s.id
  AND s.discount_kind IS NULL;

-- Время первого/последнего наблюдения
UPDATE public.shops
SET first_seen_at = coalesce(first_seen_at, updated_at),
    last_seen_at  = coalesce(last_seen_at, updated_at)
WHERE first_seen_at IS NULL OR last_seen_at IS NULL;

-- Проверка, что нормализация не склеила разные точки внутри одной сети
DO $$
DECLARE
    dup record;
BEGIN
    SELECT source_id, address_norm, count(*) AS cnt
    INTO dup
    FROM public.shops
    GROUP BY source_id, address_norm
    HAVING count(*) > 1
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION
            'Дубликаты после нормализации: source_id=%, address_norm=%, строк=%',
            dup.source_id, dup.address_norm, dup.cnt;
    END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS shops_source_norm_uidx
    ON public.shops (source_id, address_norm);

-- После восстановления дампа только с данными последовательность identity
-- может отставать от max(id) — выравниваем, иначе вставки падают на PK.
SELECT setval(
    pg_get_serial_sequence('public.shops', 'id'),
    coalesce((SELECT max(id) FROM public.shops), 0) + 1,
    false
);

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'shops_source_fk'
    ) THEN
        ALTER TABLE public.shops
            ADD CONSTRAINT shops_source_fk
            FOREIGN KEY (source_id) REFERENCES catalog.shop_sources(id);
    END IF;
END $$;

-- Ручные координаты из старого database.py (CORRECTIONS)
INSERT INTO catalog.geocode_overrides (address_norm, lat, lon, note)
SELECT py.normalize_address(v.address), v.lat, v.lon, v.address
FROM (VALUES
    ('Минск, ул. Ангарская, 36А',                 53.871291, 27.685107),
    ('Минск, ул. Алибегова, 13/1',                53.871037, 27.473608),
    ('Минск, ул. Я. Коласа, 33',                  53.924654, 27.591547),
    ('Молодечно, ул. В. Гостинец, 54',           54.307416, 26.829399),
    ('Минск, ул. Калиновского, 55 (1 этаж)',     53.947219, 27.628711),
    ('Минск, ул.Романовская Слобода, 12',        53.903292, 27.546281),
    ('Мiнск, вул. В. Харужай, 18/1',             53.921351, 27.569557),
    ('Мiнск, пр. Партызанскiм, 56/2',            53.873611, 27.631442),
    ('Мiнск, вул. В. Харужай, 8 (Камароўка)',    53.919770, 27.577381)
) AS v(address, lat, lon)
ON CONFLICT (address_norm) DO NOTHING;

-- Уже существующим точкам без координат подставляем ручные правки
UPDATE public.shops s
SET lat = o.lat, lon = o.lon, needs_geocode = false
FROM catalog.geocode_overrides o
WHERE s.address_norm = o.address_norm
  AND (s.lat IS NULL OR s.lon IS NULL);

-- Остальные точки без координат ставим в очередь ручного геокодинга
UPDATE public.shops
SET needs_geocode = true
WHERE lat IS NULL OR lon IS NULL;

INSERT INTO catalog.geocode_queue (shop_id, source_code, shop_name, address, address_norm, city)
SELECT s.id, src.code, s.shop_name, s.address, s.address_norm, s.city
FROM public.shops s
JOIN catalog.shop_sources src ON src.id = s.source_id
WHERE s.lat IS NULL OR s.lon IS NULL
ON CONFLICT (shop_id) DO NOTHING;

-- Старое ограничение уникальности по тексту адреса больше не нужно:
-- идентичность задаёт (source_id, address_norm).
ALTER TABLE public.shops DROP CONSTRAINT IF EXISTS shops_shop_name_address_key;
