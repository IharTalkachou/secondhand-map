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

-- Оценка микрорайонов по магазинам внутри (приближение по ближайшему центру)
CREATE OR REPLACE FUNCTION catalog.microdistrict_scores(
    p_date date DEFAULT current_date
) RETURNS TABLE (
    name text,
    shops bigint,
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
           coalesce(of.color,
                    CASE WHEN p_date = current_date THEN s.color END) AS color,
           coalesce(of.discount_percent,
                    CASE WHEN p_date = current_date THEN s.discount_percent END) AS percent,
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
)
SELECT name,
       count(*) AS shops,
       count(*) FILTER (WHERE color = 'green') AS green,
       count(*) FILTER (WHERE color = 'orange') AS orange,
       count(*) FILTER (WHERE color = 'red') AS red,
       count(*) FILTER (WHERE color = 'gray' OR color IS NULL) AS gray,
       round(100 * (
           0.7 * avg(CASE color
               WHEN 'green' THEN 1.0
               WHEN 'orange' THEN 0.65
               WHEN 'red' THEN 0.3
               ELSE 0.1
           END)
           + 0.3 * least(count(*), 4)::numeric / 4
       ), 0) AS score,
       max(percent) AS best_percent,
       string_agg(DISTINCT shop_name, ', ' ORDER BY shop_name) AS chains
FROM assigned
GROUP BY name
ORDER BY score DESC, shops DESC
$$ LANGUAGE sql;

CREATE OR REPLACE VIEW public.v_microdistrict_scores AS
SELECT * FROM catalog.microdistrict_scores(current_date);
