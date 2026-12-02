-- 007_analytics.sql
-- Аналитика: ближайшие магазины и оценка микрорайонов. Идемпотентно.
--
-- Микрорайоны хранятся центрами из OSM (place=suburb/quarter/neighbourhood).
-- Принадлежность магазина определяется по ближайшему центру — это приближение
-- до появления официальных полигонов.

CREATE TABLE IF NOT EXISTS catalog.microdistricts (
    id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name     text NOT NULL UNIQUE,
    name_be  text,
    osm_type text,
    osm_id   bigint,
    lat      double precision NOT NULL,
    lon      double precision NOT NULL,
    geom     geometry(Point, 4326)
             GENERATED ALWAYS AS (ST_SetSRID(ST_MakePoint(lon, lat), 4326)) STORED
);

CREATE INDEX IF NOT EXISTS microdistricts_geom_gix
    ON catalog.microdistricts USING GIST (geom);

-- Ближайшие активные магазины: в радиусе p_radius_m, иначе p_limit ближайших
CREATE OR REPLACE FUNCTION catalog.nearest_shops(
    p_lon double precision,
    p_lat double precision,
    p_radius_m integer DEFAULT 1000,
    p_limit integer DEFAULT 5,
    p_date date DEFAULT current_date
) RETURNS TABLE (
    shop_id bigint,
    shop_name text,
    address text,
    distance_m numeric,
    discount text,
    color text,
    kind text,
    offer_date date
) AS $$
WITH origin AS (
    SELECT ST_SetSRID(ST_MakePoint(p_lon, p_lat), 4326)::geography AS g
),
candidates AS (
    SELECT s.id,
           s.shop_name,
           s.address,
           ST_Distance(s.geom::geography, o.g) AS dist,
           coalesce(of.discount,
                    CASE WHEN p_date = current_date THEN s.discount END) AS discount,
           coalesce(of.color,
                    CASE WHEN p_date = current_date THEN s.color END) AS color,
           coalesce(of.kind,
                    CASE WHEN p_date = current_date THEN s.discount_kind END) AS kind,
           coalesce(of.offer_date, p_date) AS offer_date
    FROM public.shops s
    CROSS JOIN origin o
    LEFT JOIN LATERAL (
        SELECT x.*
        FROM catalog.shop_offers x
        WHERE x.shop_id = s.id AND x.offer_date = p_date
        ORDER BY CASE WHEN x.kind IN ('new_goods', 'lux', 'senior', 'weekend')
                      THEN 1 ELSE 0 END,
                 x.id
        LIMIT 1
    ) of ON true
    WHERE s.is_active
      AND s.geom IS NOT NULL
      AND (p_date = current_date OR of.shop_id IS NOT NULL)
),
near AS (
    SELECT * FROM candidates
    WHERE dist <= p_radius_m
    ORDER BY dist
    LIMIT 100
),
fallback AS (
    SELECT * FROM candidates
    WHERE NOT EXISTS (SELECT 1 FROM near)
      AND coalesce(discount, '') NOT IN ('', 'Нет специальных предложений.')
    ORDER BY dist
    LIMIT p_limit
)
SELECT id, shop_name, address, round(dist)::numeric,
       discount, color, kind, offer_date
FROM (
    SELECT * FROM near
    UNION ALL
    SELECT * FROM fallback
) result
ORDER BY dist
$$ LANGUAGE sql;

-- Ближайший микрорайон к точке
CREATE OR REPLACE FUNCTION catalog.nearest_microdistrict(
    p_lon double precision,
    p_lat double precision
) RETURNS text AS $$
    SELECT name
    FROM catalog.microdistricts
    ORDER BY geom <-> ST_SetSRID(ST_MakePoint(p_lon, p_lat), 4326)
    LIMIT 1
$$ LANGUAGE sql;

-- Оценка микрорайонов по магазинам внутри (приближение по ближайшему центру).
-- Формула «топ-3» (тестовая):
--   0.50 * средний вес трёх лучших адресов
-- + 0.35 * min(адресов с предложением, 5) / 5
-- + 0.15 * средний вес всех адресов
-- Уникальность считается по address_norm: один адрес в двух сетях = одна точка.
DROP VIEW IF EXISTS public.v_microdistrict_scores;
DROP FUNCTION IF EXISTS catalog.microdistrict_scores(date);

CREATE FUNCTION catalog.microdistrict_scores(
    p_date date DEFAULT current_date
) RETURNS TABLE (
    name text,
    shops bigint,
    locations bigint,
    offers bigint,
    green bigint,
    orange bigint,
    red bigint,
    gray bigint,
    score numeric,
    best_percent numeric,
    chains text
) AS $$
WITH offers AS (
    SELECT DISTINCT ON (shop_id)
           shop_id, color, discount_percent
    FROM catalog.shop_offers
    WHERE offer_date = p_date
    ORDER BY shop_id,
             CASE WHEN kind IN ('new_goods', 'lux', 'senior', 'weekend')
                  THEN 1 ELSE 0 END,
             id
),
assigned AS (
    SELECT s.id,
           s.shop_name,
           s.address_norm,
           CASE coalesce(of.color,
                         CASE WHEN p_date = current_date THEN s.color END)
               WHEN 'green' THEN 1.0
               WHEN 'orange' THEN 0.65
               WHEN 'red' THEN 0.3
               ELSE 0.0
           END AS w,
           coalesce(of.discount_percent,
                    CASE WHEN p_date = current_date THEN s.discount_percent END) AS pct,
           m.name
    FROM public.shops s
    LEFT JOIN offers of ON of.shop_id = s.id
    CROSS JOIN LATERAL (
        SELECT m.name
        FROM catalog.microdistricts m
        ORDER BY m.geom <-> s.geom
        LIMIT 1
    ) m
    WHERE s.is_active
      AND s.geom IS NOT NULL
      AND s.city = 'Минск'
      AND (p_date = current_date OR of.shop_id IS NOT NULL)
),
locations AS (
    -- один адрес может встречаться у нескольких сетей — берём лучший цвет
    SELECT name,
           address_norm,
           max(w) AS w,
           max(pct) AS pct
    FROM assigned
    GROUP BY name, address_norm
),
agg AS (
    SELECT l.name,
           count(*) AS locations,
           count(*) FILTER (WHERE l.w > 0) AS offers,
           count(*) FILTER (WHERE l.w >= 1.0) AS green,
           count(*) FILTER (WHERE l.w > 0.5 AND l.w < 1.0) AS orange,
           count(*) FILTER (WHERE l.w > 0 AND l.w <= 0.5) AS red,
           count(*) FILTER (WHERE l.w = 0) AS gray,
           avg(l.w) AS avg_w,
           max(l.pct) AS best_percent,
           (
               SELECT avg(t.w)
               FROM (
                   SELECT l2.w
                   FROM locations l2
                   WHERE l2.name = l.name
                   ORDER BY l2.w DESC
                   LIMIT 3
               ) t
           ) AS top3_w,
           (SELECT count(*) FROM assigned a2 WHERE a2.name = l.name) AS shops,
           (
               SELECT string_agg(DISTINCT a3.shop_name, ', ' ORDER BY a3.shop_name)
               FROM assigned a3
               WHERE a3.name = l.name
           ) AS chains
    FROM locations l
    GROUP BY l.name
)
SELECT agg.name,
       agg.shops,
       agg.locations,
       agg.offers,
       agg.green,
       agg.orange,
       agg.red,
       agg.gray,
       round(100 * (
           0.5 * coalesce(agg.top3_w, 0)
           + 0.35 * least(agg.offers, 5)::numeric / 5
           + 0.15 * agg.avg_w
       ), 0) AS score,
       agg.best_percent,
       agg.chains
FROM agg
ORDER BY score DESC, agg.locations DESC, agg.name
$$ LANGUAGE sql;

CREATE VIEW public.v_microdistrict_scores AS
SELECT * FROM catalog.microdistrict_scores(current_date);
