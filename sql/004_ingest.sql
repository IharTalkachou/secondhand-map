-- 004_ingest.sql
-- Логика сбора и применения данных. Идемпотентно.

-- Разбор одного предложения в промежуточную витрину
CREATE OR REPLACE FUNCTION ingest.stage_offer(
    p_run_id bigint,
    p_source_id integer,
    p_offer jsonb
) RETURNS bigint AS $$
DECLARE
    v_address  text := btrim(coalesce(p_offer->>'address', ''));
    v_discount text := btrim(coalesce(p_offer->>'discount', ''));
    v_norm     text := py.normalize_address(v_address);
    v_city     text := py.city_of(v_address);
    v_class    jsonb := py.classify_discount(v_discount);
    v_valid    boolean := true;
    v_reason   text;
    v_id       bigint;
BEGIN
    IF v_address = '' THEN
        v_valid := false;
        v_reason := 'пустой адрес';
    ELSIF length(v_norm) < 4 THEN
        v_valid := false;
        v_reason := 'адрес не нормализуется';
    ELSIF v_discount = '' THEN
        v_valid := false;
        v_reason := 'пустое предложение';
    END IF;

    INSERT INTO ingest.staged_offers (
        run_id, source_id, external_id, shop_name, address, address_norm, city,
        discount, color, discount_kind, discount_value, discount_percent,
        source_url, is_valid, reject_reason, raw
    ) VALUES (
        p_run_id, p_source_id, p_offer->>'external_id', coalesce(p_offer->>'shop_name', ''),
        v_address, v_norm, v_city,
        v_discount, py.color_for(v_discount), v_class->>'kind',
        NULLIF(v_class->>'value', '')::numeric,
        NULLIF(v_class->>'percent', '')::numeric,
        p_offer->>'source_url', v_valid, v_reason, p_offer
    )
    RETURNING id INTO v_id;

    RETURN v_id;
END $$ LANGUAGE plpgsql;

-- Разбор одного предложения по конкретной дате (календари, события)
CREATE OR REPLACE FUNCTION ingest.stage_daily_offer(
    p_run_id bigint,
    p_source_id integer,
    p_address_norm text,
    p_offer_date date,
    p_kind text,
    p_title text,
    p_source_url text
) RETURNS bigint AS $$
DECLARE
    v_title text := btrim(coalesce(p_title, ''));
    v_kind  text := coalesce(nullif(btrim(coalesce(p_kind, '')), ''), py.event_kind(p_title));
    v_class jsonb := py.classify_discount(v_title);
    v_id    bigint;
BEGIN
    IF p_offer_date IS NULL OR v_title = '' OR coalesce(p_address_norm, '') = '' THEN
        RETURN NULL;
    END IF;

    INSERT INTO ingest.staged_offers_daily (
        run_id, source_id, address_norm, offer_date, kind, title,
        discount, color, discount_value, discount_percent, source_url
    ) VALUES (
        p_run_id, p_source_id, p_address_norm, p_offer_date, v_kind, v_title,
        v_title, py.color_for(v_title),
        NULLIF(v_class->>'value', '')::numeric,
        NULLIF(v_class->>'percent', '')::numeric,
        p_source_url
    )
    ON CONFLICT (run_id, source_id, address_norm, offer_date, kind, title)
    DO NOTHING
    RETURNING id INTO v_id;

    RETURN v_id;
END $$ LANGUAGE plpgsql;

-- Запись изменения карточки
CREATE OR REPLACE FUNCTION ingest.log_change(
    p_shop_id bigint,
    p_run_id bigint,
    p_field text,
    p_old text,
    p_new text
) RETURNS void AS $$
BEGIN
    IF p_old IS DISTINCT FROM p_new THEN
        INSERT INTO catalog.shop_changes (shop_id, run_id, field, old_value, new_value)
        VALUES (p_shop_id, p_run_id, p_field, p_old, p_new);
    END IF;
END $$ LANGUAGE plpgsql;

-- Сбор данных одной сети: загрузка, разбор, запись в промежуточную витрину
CREATE OR REPLACE FUNCTION ingest.collect_source(
    p_run_id bigint,
    p_source_code text
) RETURNS jsonb AS $$
DECLARE
    v_src      catalog.shop_sources%ROWTYPE;
    v_resp     jsonb;
    v_body     text;
    v_parsed   jsonb;
    v_links    jsonb;
    v_item     jsonb;
    v_shop     jsonb;
    v_offer    jsonb;
    v_page     jsonb;
    v_events   jsonb;
    v_event    jsonb;
    v_cal      jsonb;
    v_day      jsonb;
    v_title    text;
    v_date     date;
    v_month    int;
    v_daynum   int;
    v_weekday  int;
    v_fetched  int := 0;
    v_parsed_n int := 0;
    v_skipped  int := 0;
    v_errors   int := 0;
    v_daily_n  int := 0;
BEGIN
    SELECT * INTO v_src FROM catalog.shop_sources WHERE code = p_source_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Неизвестный источник: %', p_source_code;
    END IF;

    v_resp := py.fetch(v_src.base_url, '{}'::jsonb, 30);
    v_body := coalesce(v_resp->>'body', '');

    IF v_resp->>'error' IS NOT NULL
       OR coalesce((v_resp->>'status')::int, 0) <> 200
       OR length(v_body) < 1000 THEN
        INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
        VALUES (p_run_id, 'error', v_src.code, v_src.base_url,
                coalesce(v_resp->>'error', 'пустой или неуспешный ответ'));
        RETURN jsonb_build_object(
            'status', 'failed', 'error', coalesce(v_resp->>'error', 'bad response'),
            'fetched', 1, 'parsed', 0, 'skipped', 0, 'errors', 1);
    END IF;

    v_fetched := 1;
    INSERT INTO ingest.raw_pages (run_id, source_id, url, http_status, content_hash, body)
    VALUES (p_run_id, v_src.id, coalesce(v_resp->>'url', v_src.base_url),
            (v_resp->>'status')::int, md5(v_body), v_body);

    IF v_src.code IN ('modamax', 'econom') THEN
        v_parsed := CASE v_src.code
            WHEN 'modamax' THEN py.parse_modamax(v_body)
            ELSE py.parse_econom(v_body)
        END;

        IF v_parsed->>'error' IS NOT NULL THEN
            INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
            VALUES (p_run_id, 'error', v_src.code, v_src.base_url, v_parsed->>'error');
            RETURN jsonb_build_object(
                'status', 'failed', 'error', v_parsed->>'error',
                'fetched', 1, 'parsed', 0, 'skipped', 0, 'errors', 1);
        END IF;

        FOR v_item IN SELECT * FROM jsonb_array_elements(coalesce(v_parsed->'offers', '[]'::jsonb)) LOOP
            PERFORM ingest.stage_offer(
                p_run_id, v_src.id,
                v_item || jsonb_build_object('shop_name', v_src.name));
            v_parsed_n := v_parsed_n + 1;
        END LOOP;

        FOR v_item IN SELECT * FROM jsonb_array_elements(coalesce(v_parsed->'skipped', '[]'::jsonb)) LOOP
            v_skipped := v_skipped + 1;
            INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
            VALUES (p_run_id, 'warn', v_src.code, v_src.base_url,
                    format('пропущено: %s (%s)',
                           coalesce(v_item->>'address', '—'),
                           coalesce(v_item->>'reason', 'без причины')));
        END LOOP;

        -- будущие события МодаМакс: дни нового товара и люкса
        IF v_src.code = 'modamax' AND v_src.events_url IS NOT NULL THEN
            v_page := py.fetch(v_src.events_url, '{}'::jsonb, 30);
            v_fetched := v_fetched + 1;

            IF v_page->>'error' IS NULL
               AND coalesce((v_page->>'status')::int, 0) = 200
               AND length(coalesce(v_page->>'body', '')) > 1000 THEN
                INSERT INTO ingest.raw_pages (run_id, source_id, url, http_status, content_hash, body)
                VALUES (p_run_id, v_src.id, v_src.events_url, (v_page->>'status')::int,
                        md5(v_page->>'body'), v_page->>'body');

                v_events := py.parse_modamax_events(v_page->>'body');
                IF v_events->>'error' IS NULL THEN
                    FOR v_shop IN SELECT * FROM jsonb_array_elements(coalesce(v_events->'shops', '[]'::jsonb)) LOOP
                        FOR v_event IN SELECT * FROM jsonb_array_elements(coalesce(v_shop->'events', '[]'::jsonb)) LOOP
                            v_month := NULLIF(v_event->>'month', '')::int;
                            v_daynum := NULLIF(v_event->>'day', '')::int;
                            v_weekday := NULLIF(v_event->>'weekday', '')::int;

                            IF v_month IS NOT NULL AND v_daynum IS NOT NULL THEN
                                v_date := make_date(
                                    extract(year from current_date)::int, v_month, v_daynum);
                                IF v_date < current_date THEN
                                    v_date := (v_date + interval '1 year')::date;
                                END IF;
                            ELSIF v_weekday IS NOT NULL THEN
                                v_date := current_date
                                    + ((v_weekday - extract(isodow from current_date)::int + 7) % 7);
                            ELSE
                                CONTINUE;
                            END IF;

                            PERFORM ingest.stage_daily_offer(
                                p_run_id, v_src.id,
                                py.normalize_address(v_shop->>'address'),
                                v_date, v_event->>'kind', v_event->>'title',
                                v_src.events_url);
                            v_daily_n := v_daily_n + 1;
                        END LOOP;
                    END LOOP;
                ELSE
                    INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                    VALUES (p_run_id, 'warn', v_src.code, v_src.events_url,
                            v_events->>'error');
                END IF;
            ELSE
                INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                VALUES (p_run_id, 'warn', v_src.code, v_src.events_url,
                        coalesce(v_page->>'error', 'не удалось получить расписание'));
            END IF;
        END IF;

    ELSIF v_src.code = 'adzenne' THEN
        v_links := py.parse_adzenne_listing(v_body);

        IF v_links->>'error' IS NOT NULL THEN
            INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
            VALUES (p_run_id, 'error', v_src.code, v_src.base_url, v_links->>'error');
            RETURN jsonb_build_object(
                'status', 'failed', 'error', v_links->>'error',
                'fetched', 1, 'parsed', 0, 'skipped', 0, 'errors', 1);
        END IF;

        FOR v_item IN SELECT * FROM jsonb_array_elements(coalesce(v_links->'links', '[]'::jsonb)) LOOP
            PERFORM pg_sleep(0.5);
            v_page := py.fetch(v_item->>'url', '{}'::jsonb, 25);
            v_fetched := v_fetched + 1;

            IF v_page->>'error' IS NOT NULL
               OR coalesce((v_page->>'status')::int, 0) <> 200
               OR length(coalesce(v_page->>'body', '')) < 500 THEN
                v_errors := v_errors + 1;
                INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                VALUES (p_run_id, 'warn', v_src.code, v_item->>'url',
                        coalesce(v_page->>'error', 'не удалось скачать страницу магазина'));
                CONTINUE;
            END IF;

            INSERT INTO ingest.raw_pages (run_id, source_id, url, http_status, content_hash, body)
            VALUES (p_run_id, v_src.id, v_item->>'url', (v_page->>'status')::int,
                    md5(v_page->>'body'), v_page->>'body');

            v_shop := py.parse_adzenne_shop(v_page->>'body');
            IF v_shop->>'error' IS NOT NULL THEN
                v_errors := v_errors + 1;
                INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                VALUES (p_run_id, 'warn', v_src.code, v_item->>'url', v_shop->>'error');
                CONTINUE;
            END IF;

            -- календарь на месяц: будущие дни и события
            v_cal := py.parse_adzenne_calendar(v_page->>'body');
            IF v_cal->>'error' IS NULL THEN
                FOR v_day IN SELECT * FROM jsonb_array_elements(coalesce(v_cal->'days', '[]'::jsonb)) LOOP
                    v_date := make_date(
                        (v_cal->>'year')::int,
                        (v_cal->>'month')::int,
                        (v_day->>'day')::int);
                    IF v_date < current_date THEN
                        CONTINUE;
                    END IF;

                    FOR v_title IN
                        SELECT value FROM jsonb_array_elements_text(
                            coalesce(v_day->'events', '[]'::jsonb)) AS x(value)
                    LOOP
                        PERFORM ingest.stage_daily_offer(
                            p_run_id, v_src.id,
                            py.normalize_address(v_item->>'address'),
                            v_date, py.event_kind(v_title), v_title,
                            v_item->>'url');
                        v_daily_n := v_daily_n + 1;
                    END LOOP;
                END LOOP;
            ELSE
                v_errors := v_errors + 1;
                INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                VALUES (p_run_id, 'warn', v_src.code, v_item->>'url', v_cal->>'error');
            END IF;

            v_offer := jsonb_build_object(
                'shop_name', v_src.name,
                'address', v_item->>'address',
                'discount', v_shop->>'discount',
                'source_url', v_item->>'url',
                'external_id', v_item->>'url',
                'raw_discount', v_shop->>'raw_discount'
            );
            PERFORM ingest.stage_offer(p_run_id, v_src.id, v_offer);
            v_parsed_n := v_parsed_n + 1;
        END LOOP;
    ELSIF v_src.code = 'megahend' THEN
        v_links := py.parse_megahend_listing(v_body);

        IF v_links->>'error' IS NOT NULL THEN
            INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
            VALUES (p_run_id, 'error', v_src.code, v_src.base_url, v_links->>'error');
            RETURN jsonb_build_object(
                'status', 'failed', 'error', v_links->>'error',
                'fetched', 1, 'parsed', 0, 'skipped', 0, 'errors', 1, 'daily', 0);
        END IF;

        FOR v_item IN SELECT * FROM jsonb_array_elements(coalesce(v_links->'links', '[]'::jsonb)) LOOP
            PERFORM pg_sleep(0.5);
            v_page := py.fetch(v_item->>'url', '{}'::jsonb, 25);
            v_fetched := v_fetched + 1;

            IF v_page->>'error' IS NOT NULL
               OR coalesce((v_page->>'status')::int, 0) <> 200
               OR length(coalesce(v_page->>'body', '')) < 1000 THEN
                v_errors := v_errors + 1;
                INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                VALUES (p_run_id, 'warn', v_src.code, v_item->>'url',
                        coalesce(v_page->>'error', 'не удалось скачать страницу магазина'));
                CONTINUE;
            END IF;

            INSERT INTO ingest.raw_pages (run_id, source_id, url, http_status, content_hash, body)
            VALUES (p_run_id, v_src.id, v_item->>'url', (v_page->>'status')::int,
                    md5(v_page->>'body'), v_page->>'body');

            v_shop := py.parse_megahend_shop(v_page->>'body');
            IF v_shop->>'error' IS NOT NULL OR coalesce(v_shop->>'address', '') = '' THEN
                v_errors := v_errors + 1;
                INSERT INTO ingest.parse_events (run_id, level, source_code, url, message)
                VALUES (p_run_id, 'warn', v_src.code, v_item->>'url',
                        coalesce(v_shop->>'error', 'не удалось разобрать магазин'));
                CONTINUE;
            END IF;

            -- сегодняшняя скидка из календаря
            v_title := 'Нет данных об акциях';
            FOR v_event IN SELECT * FROM jsonb_array_elements(coalesce(v_shop->'offers', '[]'::jsonb)) LOOP
                IF (v_event->>'date')::date = current_date THEN
                    v_title := v_event->>'discount';
                    EXIT;
                END IF;
            END LOOP;

            v_offer := jsonb_build_object(
                'shop_name', v_src.name,
                'address', v_shop->>'address',
                'discount', v_title,
                'source_url', v_item->>'url',
                'external_id', v_item->>'url'
            );
            PERFORM ingest.stage_offer(p_run_id, v_src.id, v_offer);
            v_parsed_n := v_parsed_n + 1;

            -- скидки по дням на 3-недельный цикл
            FOR v_event IN SELECT * FROM jsonb_array_elements(coalesce(v_shop->'offers', '[]'::jsonb)) LOOP
                v_date := (v_event->>'date')::date;
                IF v_date < current_date THEN
                    CONTINUE;
                END IF;
                PERFORM ingest.stage_daily_offer(
                    p_run_id, v_src.id,
                    py.normalize_address(v_shop->>'address'),
                    v_date,
                    py.event_kind(v_event->>'discount'),
                    v_event->>'discount',
                    v_item->>'url');
                v_daily_n := v_daily_n + 1;
            END LOOP;
        END LOOP;
    END IF;

    RETURN jsonb_build_object(
        'status', CASE WHEN v_errors > 0 THEN 'partial' ELSE 'ok' END,
        'fetched', v_fetched,
        'parsed', v_parsed_n,
        'skipped', v_skipped,
        'errors', v_errors,
        'daily', v_daily_n);
END $$ LANGUAGE plpgsql;

-- Применение собранных данных одной сети к рабочей таблице
CREATE OR REPLACE FUNCTION ingest.apply_source(
    p_run_id bigint,
    p_source_id integer,
    p_allow_deactivate boolean DEFAULT true
) RETURNS jsonb AS $$
DECLARE
    v_src          catalog.shop_sources%ROWTYPE;
    v_row          ingest.staged_offers%ROWTYPE;
    v_daily        ingest.staged_offers_daily%ROWTYPE;
    v_old          public.shops%ROWTYPE;
    v_shop_id      bigint;
    v_lat          double precision;
    v_lon          double precision;
    v_valid        int;
    v_rejected     int;
    v_inserted     int := 0;
    v_updated      int := 0;
    v_deactivated  int := 0;
    v_reactivated  int := 0;
    v_offers       int := 0;
    v_changed      boolean;
    v_ok           boolean;
BEGIN
    SELECT * INTO v_src FROM catalog.shop_sources WHERE id = p_source_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Неизвестный источник id=%', p_source_id;
    END IF;

    SELECT count(*) FILTER (WHERE is_valid),
           count(*) FILTER (WHERE NOT is_valid)
    INTO v_valid, v_rejected
    FROM ingest.staged_offers
    WHERE run_id = p_run_id AND source_id = p_source_id;

    -- деактивация и очистка будущих событий только при полной выдаче
    v_ok := p_allow_deactivate AND v_valid >= v_src.min_rows AND v_rejected = 0;

    FOR v_row IN
        SELECT * FROM ingest.staged_offers
        WHERE run_id = p_run_id AND source_id = p_source_id AND is_valid
        ORDER BY address_norm
    LOOP
        SELECT * INTO v_old
        FROM public.shops
        WHERE source_id = p_source_id AND address_norm = v_row.address_norm;

        IF FOUND THEN
            v_changed := v_old.discount IS DISTINCT FROM v_row.discount
                      OR v_old.color IS DISTINCT FROM v_row.color;

            PERFORM ingest.log_change(v_old.id, p_run_id, 'discount', v_old.discount, v_row.discount);
            PERFORM ingest.log_change(v_old.id, p_run_id, 'color', v_old.color, v_row.color);
            IF v_old.is_active IS DISTINCT FROM true THEN
                PERFORM ingest.log_change(v_old.id, p_run_id, 'is_active', 'false', 'true');
                v_reactivated := v_reactivated + 1;
            END IF;

            -- координаты не перезаписываем, если уже есть; иначе берём ручную правку
            v_lat := coalesce(v_old.lat, (
                SELECT lat FROM catalog.geocode_overrides WHERE address_norm = v_row.address_norm));
            v_lon := coalesce(v_old.lon, (
                SELECT lon FROM catalog.geocode_overrides WHERE address_norm = v_row.address_norm));

            UPDATE public.shops SET
                shop_name        = v_row.shop_name,
                address          = v_row.address,
                city             = v_row.city,
                discount         = v_row.discount,
                color            = v_row.color,
                discount_kind    = v_row.discount_kind,
                discount_value   = v_row.discount_value,
                discount_percent = v_row.discount_percent,
                source_url       = v_row.source_url,
                lat              = v_lat,
                lon              = v_lon,
                needs_geocode    = (v_lat IS NULL),
                is_active        = true,
                deactivated_at   = NULL,
                last_seen_at     = now(),
                changed_at       = CASE WHEN v_changed THEN now() ELSE changed_at END,
                updated_at       = now()
            WHERE id = v_old.id;

            v_updated := v_updated + 1;

        ELSE
            SELECT lat, lon INTO v_lat, v_lon
            FROM catalog.geocode_overrides
            WHERE address_norm = v_row.address_norm;

            INSERT INTO public.shops (
                source_id, external_id, shop_name, address, address_norm, city,
                discount, color, discount_kind, discount_value, discount_percent,
                lat, lon, source_url, is_active, first_seen_at, last_seen_at,
                changed_at, needs_geocode
            ) VALUES (
                p_source_id, v_row.external_id, v_row.shop_name, v_row.address,
                v_row.address_norm, v_row.city,
                v_row.discount, v_row.color, v_row.discount_kind,
                v_row.discount_value, v_row.discount_percent,
                v_lat, v_lon, v_row.source_url, true, now(), now(), now(),
                (v_lat IS NULL)
            )
            RETURNING id INTO v_old.id;

            IF v_lat IS NULL THEN
                INSERT INTO catalog.geocode_queue (
                    shop_id, source_code, shop_name, address, address_norm, city
                ) VALUES (
                    v_old.id, v_src.code, v_row.shop_name, v_row.address,
                    v_row.address_norm, v_row.city
                )
                ON CONFLICT (shop_id) DO UPDATE
                    SET status = 'pending',
                        source_code = excluded.source_code,
                        shop_name = excluded.shop_name,
                        address = excluded.address,
                        address_norm = excluded.address_norm,
                        city = excluded.city;
            END IF;

            v_inserted := v_inserted + 1;
        END IF;
    END LOOP;

    -- предложения по датам из календарей и расписаний
    FOR v_daily IN
        SELECT * FROM ingest.staged_offers_daily
        WHERE run_id = p_run_id AND source_id = p_source_id
    LOOP
        SELECT id INTO v_shop_id
        FROM public.shops
        WHERE source_id = p_source_id AND address_norm = v_daily.address_norm;

        CONTINUE WHEN v_shop_id IS NULL;

        INSERT INTO catalog.shop_offers (
            shop_id, offer_date, kind, title, discount, color,
            discount_value, discount_percent, source_url, run_id
        ) VALUES (
            v_shop_id, v_daily.offer_date, v_daily.kind, v_daily.title,
            v_daily.discount, v_daily.color, v_daily.discount_value,
            v_daily.discount_percent, v_daily.source_url, p_run_id
        )
        ON CONFLICT (shop_id, offer_date, kind, title) DO UPDATE
        SET discount = excluded.discount,
            color = excluded.color,
            discount_value = excluded.discount_value,
            discount_percent = excluded.discount_percent,
            source_url = excluded.source_url,
            run_id = excluded.run_id,
            fetched_at = now();

        v_offers := v_offers + 1;
    END LOOP;

    -- убираем отменённые будущие события, если сеть отдала полный календарь
    IF v_ok AND EXISTS (
        SELECT 1 FROM ingest.staged_offers_daily
        WHERE run_id = p_run_id AND source_id = p_source_id
    ) THEN
        DELETE FROM catalog.shop_offers o
        USING public.shops s
        WHERE o.shop_id = s.id
          AND s.source_id = p_source_id
          AND o.offer_date >= current_date
          AND o.offer_date <= (
              SELECT max(offer_date) FROM ingest.staged_offers_daily
              WHERE run_id = p_run_id AND source_id = p_source_id
          )
          AND NOT EXISTS (
              SELECT 1 FROM ingest.staged_offers_daily d
              WHERE d.run_id = p_run_id
                AND d.source_id = p_source_id
                AND d.address_norm = s.address_norm
                AND d.offer_date = o.offer_date
                AND d.kind = o.kind
                AND d.title = o.title
          );
    END IF;

    -- сегодняшнее предложение для сетей без календаря
    FOR v_row IN
        SELECT * FROM ingest.staged_offers
        WHERE run_id = p_run_id AND source_id = p_source_id AND is_valid
    LOOP
        SELECT id INTO v_shop_id
        FROM public.shops
        WHERE source_id = p_source_id AND address_norm = v_row.address_norm;

        CONTINUE WHEN v_shop_id IS NULL;

        IF NOT EXISTS (
            SELECT 1 FROM catalog.shop_offers
            WHERE shop_id = v_shop_id AND offer_date = current_date
        ) THEN
            INSERT INTO catalog.shop_offers (
                shop_id, offer_date, kind, title, discount, color,
                discount_value, discount_percent, source_url, run_id
            ) VALUES (
                v_shop_id, current_date,
                coalesce(nullif(v_row.discount_kind, ''), 'other'),
                coalesce(nullif(v_row.discount, ''), 'Без предложения'),
                v_row.discount, v_row.color, v_row.discount_value,
                v_row.discount_percent, v_row.source_url, p_run_id
            )
            ON CONFLICT (shop_id, offer_date, kind, title) DO UPDATE
            SET discount = excluded.discount,
                color = excluded.color,
                discount_value = excluded.discount_value,
                discount_percent = excluded.discount_percent,
                source_url = excluded.source_url,
                run_id = excluded.run_id,
                fetched_at = now();

            v_offers := v_offers + 1;
        END IF;
    END LOOP;

    -- деактивация только при полной и правдоподобной выдаче
    IF v_ok THEN
        FOR v_old IN
            SELECT s.* FROM public.shops s
            WHERE s.source_id = p_source_id
              AND s.is_active
              AND NOT EXISTS (
                  SELECT 1 FROM ingest.staged_offers o
                  WHERE o.run_id = p_run_id
                    AND o.source_id = p_source_id
                    AND o.is_valid
                    AND o.address_norm = s.address_norm
              )
        LOOP
            UPDATE public.shops
            SET is_active = false, deactivated_at = now(),
                changed_at = now(), updated_at = now()
            WHERE id = v_old.id;

            PERFORM ingest.log_change(v_old.id, p_run_id, 'is_active', 'true', 'false');
            v_deactivated := v_deactivated + 1;
        END LOOP;
    END IF;

    IF v_ok THEN
        UPDATE catalog.shop_sources SET last_ok_at = now() WHERE id = p_source_id;
    END IF;

    RETURN jsonb_build_object(
        'status', CASE WHEN v_ok THEN 'ok' ELSE 'partial' END,
        'valid', v_valid,
        'rejected', v_rejected,
        'inserted', v_inserted,
        'updated', v_updated,
        'reactivated', v_reactivated,
        'deactivated', v_deactivated,
        'offers', v_offers,
        'deactivation_allowed', v_ok);
END $$ LANGUAGE plpgsql;

-- Полный прогон: сеть за сетью, с фиксацией каждой фазы
CREATE OR REPLACE PROCEDURE ingest.run_all(
    p_trigger text DEFAULT 'manual'
) AS $$
DECLARE
    v_run_id  bigint;
    v_src     record;
    v_collect jsonb;
    v_apply   jsonb;
    v_status  text := 'ok';
    v_failed  boolean;
    v_error   text;
    v_allow   boolean;
BEGIN
    IF NOT pg_try_advisory_lock(721501) THEN
        RAISE NOTICE 'Сбор уже выполняется другим процессом';
        RETURN;
    END IF;

    INSERT INTO ingest.parse_runs (trigger) VALUES (p_trigger)
    RETURNING id INTO v_run_id;

    COMMIT;

    FOR v_src IN SELECT * FROM catalog.shop_sources WHERE enabled ORDER BY id LOOP
        INSERT INTO ingest.parse_run_sources (run_id, source_id)
        VALUES (v_run_id, v_src.id);
        COMMIT;

        v_failed := false;
        v_error := NULL;
        v_collect := NULL;
        v_apply := NULL;

        BEGIN
            v_collect := ingest.collect_source(v_run_id, v_src.code);
        EXCEPTION WHEN OTHERS THEN
            v_failed := true;
            v_error := SQLERRM;
        END;
        COMMIT;

        IF NOT v_failed AND coalesce(v_collect->>'status', 'failed') <> 'failed' THEN
            v_allow := coalesce(v_collect->>'status', '') = 'ok';
            BEGIN
                v_apply := ingest.apply_source(v_run_id, v_src.id, v_allow);
            EXCEPTION WHEN OTHERS THEN
                v_failed := true;
                v_error := SQLERRM;
            END;
            COMMIT;
        END IF;

        IF v_failed OR coalesce(v_collect->>'status', 'failed') = 'failed' THEN
            UPDATE ingest.parse_run_sources
            SET status = 'failed',
                error = coalesce(v_error, v_collect->>'error', 'сбой сбора'),
                fetched = coalesce((v_collect->>'fetched')::int, 0),
                finished_at = now()
            WHERE run_id = v_run_id AND source_id = v_src.id;

            INSERT INTO ingest.parse_events (run_id, level, source_code, message)
            VALUES (v_run_id, 'error', v_src.code,
                    coalesce(v_error, v_collect->>'error', 'сбой сбора'));
            v_status := 'partial';
        ELSE
            UPDATE ingest.parse_run_sources
            SET status = coalesce(v_apply->>'status', 'partial'),
                fetched = coalesce((v_collect->>'fetched')::int, 0),
                parsed = coalesce((v_collect->>'parsed')::int, 0),
                skipped = coalesce((v_collect->>'skipped')::int, 0),
                inserted = coalesce((v_apply->>'inserted')::int, 0),
                updated = coalesce((v_apply->>'updated')::int, 0),
                deactivated = coalesce((v_apply->>'deactivated')::int, 0),
                finished_at = now()
            WHERE run_id = v_run_id AND source_id = v_src.id;

            IF coalesce(v_apply->>'status', 'partial') <> 'ok' THEN
                v_status := 'partial';
            END IF;
        END IF;
        COMMIT;
    END LOOP;

    PERFORM ingest.cleanup();

    UPDATE ingest.parse_runs
    SET finished_at = now(),
        status = v_status,
        stats = (
            SELECT jsonb_object_agg(src.code, jsonb_build_object(
                'status', rs.status,
                'fetched', rs.fetched,
                'parsed', rs.parsed,
                'inserted', rs.inserted,
                'updated', rs.updated,
                'deactivated', rs.deactivated))
            FROM ingest.parse_run_sources rs
            JOIN catalog.shop_sources src ON src.id = rs.source_id
            WHERE rs.run_id = v_run_id
        )
    WHERE id = v_run_id;

    RAISE NOTICE 'Прогон % завершён: %', v_run_id, v_status;
    PERFORM pg_advisory_unlock(721501);
    COMMIT;
END $$ LANGUAGE plpgsql;

-- Состояние источников для мониторинга
CREATE OR REPLACE FUNCTION ingest.health()
RETURNS TABLE (
    source_code text,
    last_ok_at timestamptz,
    last_run_at timestamptz,
    last_status text,
    active_shops bigint,
    stale_hours numeric
) AS $$
    SELECT s.code,
           s.last_ok_at,
           (SELECT max(r.started_at)
              FROM ingest.parse_runs r
              JOIN ingest.parse_run_sources rs ON rs.run_id = r.id
             WHERE rs.source_id = s.id),
           (SELECT rs.status
              FROM ingest.parse_run_sources rs
              JOIN ingest.parse_runs r ON r.id = rs.run_id
             WHERE rs.source_id = s.id
             ORDER BY r.started_at DESC
             LIMIT 1),
           (SELECT count(*) FROM public.shops sh
             WHERE sh.source_id = s.id AND sh.is_active),
           round(extract(epoch FROM (now() - s.last_ok_at)) / 3600, 1)
    FROM catalog.shop_sources s
    ORDER BY s.id
$$ LANGUAGE sql;

-- Отпечаток активного набора данных (для проверки идемпотентности)
CREATE OR REPLACE FUNCTION ingest.fingerprint()
RETURNS jsonb AS $$
    SELECT jsonb_build_object(
        'count', count(*),
        'fingerprint', md5(string_agg(
            shop_name || '|' || address || '|' || coalesce(discount, '') || '|' ||
            coalesce(color, '') || '|' || coalesce(lat::text, '') || '|' ||
            coalesce(lon::text, ''),
            E'\n' ORDER BY source_id, address_norm))
    )
    FROM public.shops
    WHERE is_active
$$ LANGUAGE sql;

-- Чистка старых снапшотов и журналов (ретеншен)
CREATE OR REPLACE FUNCTION ingest.cleanup(
    p_raw_days integer DEFAULT 30,
    p_event_days integer DEFAULT 90,
    p_run_days integer DEFAULT 365
) RETURNS jsonb AS $$
DECLARE
    v_raw   integer;
    v_event integer;
    v_runs  integer;
BEGIN
    DELETE FROM ingest.raw_pages
    WHERE fetched_at < now() - make_interval(days => p_raw_days);
    GET DIAGNOSTICS v_raw = ROW_COUNT;

    DELETE FROM ingest.parse_events
    WHERE ts < now() - make_interval(days => p_event_days);
    GET DIAGNOSTICS v_event = ROW_COUNT;

    DELETE FROM ingest.parse_runs
    WHERE started_at < now() - make_interval(days => p_run_days)
      AND status <> 'running';
    GET DIAGNOSTICS v_runs = ROW_COUNT;

    RETURN jsonb_build_object(
        'raw_pages', v_raw, 'events', v_event, 'runs', v_runs);
END $$ LANGUAGE plpgsql;

-- Последний прогон (удобно для скриптов и проверок)
CREATE OR REPLACE FUNCTION ingest.last_run()
RETURNS jsonb AS $$
    SELECT jsonb_build_object(
        'id', r.id,
        'status', r.status,
        'started_at', r.started_at,
        'finished_at', r.finished_at,
        'trigger', r.trigger,
        'stats', r.stats,
        'error', r.error)
    FROM ingest.parse_runs r
    ORDER BY r.id DESC
    LIMIT 1
$$ LANGUAGE sql;
