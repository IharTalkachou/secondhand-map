-- 005_views.sql
-- Представления для QGIS/CoGIS и мониторинга. Идемпотентно.

CREATE OR REPLACE VIEW public.v_shops_active AS
SELECT id, shop_name, address, city, discount, color,
       discount_kind, discount_value, discount_percent,
       lat, lon, geom, source_id, source_url,
       first_seen_at, last_seen_at, changed_at, updated_at
FROM public.shops
WHERE is_active AND geom IS NOT NULL;

COMMENT ON VIEW public.v_shops_active IS
    'Активные магазины с координатами для карты (QGIS/CoGIS)';

CREATE OR REPLACE VIEW public.v_shops_all AS
SELECT id, source_id, shop_name, address, address_norm, city,
       discount, color, discount_kind, discount_value, discount_percent,
       lat, lon, geom, is_active, needs_geocode, source_url,
       first_seen_at, last_seen_at, changed_at, deactivated_at, updated_at
FROM public.shops;

CREATE OR REPLACE VIEW public.v_last_runs AS
SELECT r.id, r.started_at, r.finished_at, r.status, r.trigger, r.stats
FROM ingest.parse_runs r
ORDER BY r.started_at DESC;

CREATE OR REPLACE VIEW public.v_geocode_queue AS
SELECT q.id, q.status, q.shop_name, q.address, q.city,
       q.source_code, q.created_at, q.exported_at, q.geocoded_at, q.note
FROM catalog.geocode_queue q
WHERE q.status IN ('pending', 'exported')
ORDER BY q.created_at;

CREATE OR REPLACE VIEW public.v_parse_events AS
SELECT e.id, e.run_id, e.ts, e.level, e.source_code, e.url, e.message
FROM ingest.parse_events e
ORDER BY e.ts DESC;
