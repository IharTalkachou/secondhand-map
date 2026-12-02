-- 008_new_networks.sql
-- Новые сети: Мегахенд (с календарём), Happy Hand, Э-Класс, the ШМОТКИ.
-- Точки добавлены с координатами Nominatim; повторный запуск идемпотентен.
-- Для сетей без парсера enabled = false: они не участвуют в прогоне и не
-- могут быть деактивированы.

INSERT INTO catalog.shop_sources (code, name, base_url, enabled, min_rows) VALUES
    ('megahend', 'Мегахенд',   'https://mega-hand.by/magaziny/minsk/', true,  5),
    ('happyhand','Happy Hand', 'https://secondminsk.by/',              false, 3),
    ('eclass',   'Э-Класс',    '',                                     false, 1),
    ('shmotki',  'the ШМОТКИ', '',                                     false, 1)
ON CONFLICT (code) DO UPDATE
SET name = excluded.name,
    base_url = excluded.base_url,
    min_rows = excluded.min_rows;

WITH src AS (
    SELECT id, code FROM catalog.shop_sources
    WHERE code IN ('megahend', 'happyhand', 'eclass', 'shmotki')
)
INSERT INTO public.shops (
    source_id, external_id, shop_name, address, address_norm, city,
    discount, color, discount_kind, lat, lon, source_url,
    is_active, first_seen_at, last_seen_at, changed_at, needs_geocode
)
SELECT s.id,
       d.source_url,
       d.shop_name,
       d.address,
       py.normalize_address(d.address),
       py.city_of(d.address),
       'Нет данных об акциях',
       'gray',
       'other',
       d.lat,
       d.lon,
       d.source_url,
       true,
       now(),
       now(),
       now(),
       false
FROM (VALUES
    -- Мегахенд
    ('megahend', 'Мегахенд', 'Минск, ул. Брикета, 2', 53.9089922, 27.4153606,
     'https://mega-hand.by/magaziny/pervyj-magazin-megahend-v-minske/'),
    ('megahend', 'Мегахенд', 'Минск, ул. Сурганова, 57А', 53.9292998, 27.5808681,
     'https://mega-hand.by/magaziny/skoro-otkrytie-novogo-magazina-megahend-v-minske/'),
    ('megahend', 'Мегахенд', 'Минск, ул. Ложинская, 22', 53.9518552, 27.6816464,
     'https://mega-hand.by/magaziny/ul-lozhinskaya-22/'),
    ('megahend', 'Мегахенд', 'Минск, ул. Маяковского, 146', 53.8713380, 27.5689008,
     'https://mega-hand.by/magaziny/shestoj-magazin-megahend-v-minske/'),
    ('megahend', 'Мегахенд', 'Минск, ул. Рудобельская, 3', 53.8612302, 27.6382946,
     'https://mega-hand.by/magaziny/novyj-magazin-megahend-v-minske/'),
    -- Happy Hand
    ('happyhand', 'Happy Hand', 'Минск, ул. Пулихова, 21', 53.8974665, 27.5799237,
     'https://secondminsk.by/ul-pukhlikova-21.html'),
    ('happyhand', 'Happy Hand', 'Минск, Логойский тракт, 15/1', 53.9430586, 27.6084903,
     'https://secondminsk.by/second-hand-logoysky-trakt-minsk.html'),
    ('happyhand', 'Happy Hand', 'Минск, ул. Могилевская, 5', 53.8839867, 27.5395783,
     'https://secondminsk.by/ul-mogilevskaya-5.html'),
    -- Э-Класс
    ('eclass', 'Э-Класс', 'Минск, ул. Восточная, 125', 53.9382023, 27.5968663, NULL),
    -- the ШМОТКИ
    ('shmotki', 'the ШМОТКИ', 'Минск, ул. Червякова, 62', 53.9300463, 27.5494933, NULL)
) AS d(code, shop_name, address, lat, lon, source_url)
JOIN src s ON s.code = d.code
ON CONFLICT (source_id, address_norm) DO UPDATE
SET shop_name = excluded.shop_name,
    address = excluded.address,
    city = excluded.city,
    lat = excluded.lat,
    lon = excluded.lon,
    source_url = excluded.source_url,
    is_active = true,
    deactivated_at = NULL,
    last_seen_at = now(),
    updated_at = now();
