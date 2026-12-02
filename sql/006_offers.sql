-- 006_offers.sql
-- Представления и функции для показа предложений по датам. Идемпотентно.

CREATE OR REPLACE VIEW public.v_shop_offers AS
SELECT s.id AS shop_id,
       s.shop_name,
       s.address,
       s.city,
       s.geom,
       o.offer_date,
       o.kind,
       o.title,
       o.discount,
       o.color,
       o.discount_value,
       o.discount_percent,
       o.source_url
FROM public.shops s
JOIN catalog.shop_offers o ON o.shop_id = s.id
WHERE s.is_active;

COMMENT ON VIEW public.v_shop_offers IS
    'Активные магазины с предложениями и событиями по датам';

-- Ближайшая неделя: сегодня + 7 дней
CREATE OR REPLACE VIEW public.v_offers_7d AS
SELECT *
FROM public.v_shop_offers
WHERE offer_date BETWEEN current_date AND current_date + 7;

-- Предложения на конкретную дату (для выбора «сегодня / завтра / +7 дней»)
CREATE OR REPLACE FUNCTION catalog.offers_on(p_date date DEFAULT current_date)
RETURNS TABLE (
    shop_id bigint,
    shop_name text,
    address text,
    city text,
    offer_date date,
    kind text,
    title text,
    discount text,
    color text,
    discount_value numeric,
    discount_percent numeric,
    source_url text,
    geom geometry
) AS $$
    SELECT s.id, s.shop_name, s.address, s.city, o.offer_date, o.kind, o.title,
           o.discount, o.color, o.discount_value, o.discount_percent,
           o.source_url, s.geom
    FROM public.shops s
    JOIN catalog.shop_offers o ON o.shop_id = s.id
    WHERE s.is_active
      AND o.offer_date = p_date
    ORDER BY s.shop_name, s.address
$$ LANGUAGE sql;

-- Доступные даты с предложениями (для селектора в приложении)
CREATE OR REPLACE VIEW public.v_offer_dates AS
SELECT offer_date,
       count(*) AS offers,
       count(DISTINCT shop_id) AS shops
FROM catalog.shop_offers
WHERE offer_date BETWEEN current_date AND current_date + 7
GROUP BY offer_date
ORDER BY offer_date;
