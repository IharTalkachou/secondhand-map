'''
УСТАРЕЛО с 02.12.2026.

Сбор и обновление данных перенесены в PostgreSQL:
    CALL ingest.run_all('cron');

Актуальная реализация — sql/002_py.sql и sql/004_ingest.sql,
запуск — scripts/run_ingest.ps1. Файл оставлен как архив; ручные
координаты из CORRECTIONS перенесены в catalog.geocode_overrides.
'''

import os
import sys
import time
from contextlib import contextmanager
from datetime import datetime

from db import ensure_database, get_connection
from scraper import get_discounts

# Каталог с логами прогонов (создаётся автоматически, в git не попадает)
LOG_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'logs')

CORRECTIONS = {
    'Минск, ул. Ангарская, 36А': (53.871291, 27.685107),
    'Минск, ул. Алибегова, 13/1': (53.871037, 27.473608),
    'Минск, ул. Я. Коласа, 33': (53.924654, 27.591547),
    'Молодечно, ул. В. Гостинец, 54': (54.307416, 26.829399),
    'Минск, ул. Калиновского, 55 (1 этаж)': (53.947219, 27.628711),
    'Минск, ул.Романовская Слобода, 12': (53.903292, 27.546281),
    'Мiнск, вул. В. Харужай, 18/1': (53.921351, 27.569557),
    'Мiнск, пр. Партызанскiм, 56/2': (53.873611, 27.631442),
    'Мiнск, вул. В. Харужай, 8 (Камароўка)': (53.919770, 27.577381)
}


class _Tee:
    '''Поток, который пишет одновременно в консоль и в файл лога.'''

    def __init__(self, *streams):
        self._streams = streams

    def write(self, data):
        for stream in self._streams:
            encoding = getattr(stream, 'encoding', None) or 'utf-8'
            try:
                stream.write(data)
            except UnicodeEncodeError:
                # консоль под Windows может не поддерживать эмодзи —
                # пишем символы-заменители вместо падения всего прогона
                stream.write(data.encode(encoding, 'replace').decode(encoding))
        return len(data)

    def flush(self):
        for stream in self._streams:
            stream.flush()

    def isatty(self):
        return False


@contextmanager
def run_log():
    '''
    Записывает весь вывод прогона (парсер + запись в БД) в файл
    logs/run_<дата>_<время>.log. Путь к файлу доступен в блоке with.
    '''
    os.makedirs(LOG_DIR, exist_ok=True)
    path = os.path.join(
        LOG_DIR, datetime.now().strftime('run_%Y-%m-%d_%H-%M-%S.log')
    )

    original_out, original_err = sys.stdout, sys.stderr
    with open(path, 'w', encoding='utf-8') as log_file:
        sys.stdout = _Tee(original_out, log_file)
        sys.stderr = _Tee(original_err, log_file)
        try:
            print(f'=== Прогон начат: {datetime.now():%Y-%m-%d %H:%M:%S} ===')
            yield path
        except BaseException as e:
            print(f'=== Прогон прерван: {type(e).__name__}: {e} ===')
            raise
        finally:
            print(f'=== Прогон завершён: {datetime.now():%Y-%m-%d %H:%M:%S} ===')
            sys.stdout, sys.stderr = original_out, original_err


def count_by_network(conn):
    '''Возвращает количество магазинов в базе по сетям.'''
    with conn.cursor() as cursor:
        cursor.execute(
            'SELECT shop_name, count(*) AS cnt FROM shops '
            'GROUP BY shop_name ORDER BY shop_name'
        )
        return cursor.fetchall()


def data_fingerprint(conn):
    '''
    Возвращает отпечаток содержимого таблицы shops (без updated_at):
    хеш от названий, адресов, скидок, цветов и координат.
    По нему видно, воспроизводится ли набор данных от прогона к прогону.
    '''
    with conn.cursor() as cursor:
        cursor.execute('''
            SELECT
                count(*) AS cnt,
                md5(string_agg(
                    shop_name || '|' || address || '|' ||
                    coalesce(discount, '') || '|' || coalesce(color, '') || '|' ||
                    coalesce(lat::text, '') || '|' || coalesce(lon::text, ''),
                    E'\\n' ORDER BY shop_name, address
                )) AS fingerprint
            FROM shops
        ''')
        return cursor.fetchone()


def init_db():
    '''Создаёт базу данных и таблицу магазинов, если их ещё нет.'''
    ensure_database()

    with get_connection() as conn:
        conn.execute('''
            CREATE TABLE IF NOT EXISTS shops (
                id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                shop_name TEXT NOT NULL,
                address TEXT NOT NULL,
                discount TEXT,
                color TEXT,
                lat DOUBLE PRECISION,
                lon DOUBLE PRECISION,
                updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
                UNIQUE (shop_name, address)
            )
        ''')


def get_coordinates(address):
    # Проверяю наличие координат для адреса в CORRECTIONS
    if address in CORRECTIONS:
        print(f'   [!] Применена ручная правка для: {address}')
        return CORRECTIONS[address]

    # Если правленного адреса нет, буду опрашивать Nominatim
    from geopy import Nominatim

    # создаю объект геолокатора
    geolocator = Nominatim(user_agent='secondhand_map_pet_project')

    # очистка адреса для улучшения поисковых возможностей
    clean_address = address.\
        replace('г.', '').\
        replace('вул.', '').\
        replace('ул.', '').\
        replace('пр-т', '').\
        replace('тр-т', '').\
        replace('/', ' к').\
        replace('пр.', '')

    try:
        location = geolocator.geocode(clean_address)

        if location:
            # вывод этапов поиска для отладки
            print(f'  [Check] Запрос для поиска: {clean_address} > Результат: {location.address}')

            return location.latitude, location.longitude

        print(f'  [Warn] Nominatim ничего не нашел по запросу: {clean_address}')

    except Exception as e:
        print(f'  [Error] Ошибка геокодинга для {address}: {e}')

    return None, None


def save_to_db(scraped_data):
    conn = get_connection()

    try:
        cursor = conn.cursor()

        print(f'\n--- Начало обновления базы данных ---')

        # проверка существования дубликатов
        # если парсер вернул неуникальную ПАРУ (название, адрес), учитываем только первую
        unique_data = []
        seen_in_batch = set()

        for item in scraped_data:
            unique_key = (item.get('shop_name', 'Unknown'), item['address'])

            if unique_key not in seen_in_batch:
                unique_data.append(item)
                seen_in_batch.add(unique_key)
            else:
                print(f'  [Warn] Дубликат в данных парсера: {unique_key}. Игнорируется.')

        scraped_data = unique_data

        # загрузка существующей базы в память
        # создается словарь {('название', 'адрес'): row_id}
        cursor.execute('SELECT id, shop_name, address FROM shops')
        existing_shops = {
            (row['shop_name'], row['address']): row['id']
            for row in cursor.fetchall()
        }

        print(f'В базе данных найдено {len(existing_shops)} магазинов.')

        # далее - список ПАР (название, адрес), которые обработаны в этом запуске (чтобы удалить лишнее)
        processed_keys = []

        # счётчики - для статистики
        cnt_updated = 0
        cnt_inserted = 0
        cnt_error = 0

        # обработка новых данных
        for item in scraped_data:
            shop_name = item.get('shop_name', 'Unknown')
            address = item['address']
            discount = item['discount']
            color = item.get('color', 'gray')

            current_key = (shop_name, address)
            processed_keys.append(current_key)

            # логика А: магазин уже есть в базе
            # (UPDATE) обновляются скидка, цвет и время;
            # координаты заново не собираем
            if current_key in existing_shops:
                cursor.execute('''
                    UPDATE shops
                    SET discount = %s, color = %s, updated_at = CURRENT_TIMESTAMP
                    WHERE shop_name = %s AND address = %s
                ''', (discount, color, shop_name, address))
                cnt_updated += 1

            # логика Б: магазин по новому адресу или новый магазин сети по существующему адресу
            # (INSERT) добавляем магазин, делаем геокодирование
            else:
                print(f' [New] Найден новый магазин {shop_name} по адресу {address}')
                lat, lon = get_coordinates(address)

                if lat is not None and lon is not None:
                    cursor.execute('''
                        INSERT INTO shops (shop_name, address, discount, color, lat, lon)
                        VALUES (%s, %s, %s, %s, %s, %s)
                    ''', (shop_name, address, discount, color, lat, lon))
                    cnt_inserted += 1

                    if address not in CORRECTIONS:
                        time.sleep(1)
                else:
                    print(f' [Warn] {shop_name}: Не удалось найти координаты для нового магазина {address}')
                    cnt_error += 1

        # логика В: адрес есть в существующих, но его нет в обработанных - магазина больше нет на сайте
        # (DELETE) удаляем магазин по адресу из базы данных
        cnt_deleted = 0
        for old_key, old_id in existing_shops.items():
            if old_key not in processed_keys:
                print(f'  [Warn] Магазин {old_key} больше не существует, удаляется.')
                cursor.execute('DELETE FROM shops WHERE id = %s', (old_id,))
                cnt_deleted += 1

        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()

    print(f'\n --- Статистика ---')
    print(f"Всего получено от парсера: {len(scraped_data)}")
    print(f"Обновлено (без геокодинга): {cnt_updated}")
    print(f"Добавлено новых: {cnt_inserted}")
    print(f"Удалено старых: {cnt_deleted}")
    print(f"Ошибок геокодинга: {cnt_error}")


if __name__ == '__main__':
    with run_log() as log_path:
        try:
            print(f'Файл лога: {log_path}')

            init_db()

            # срез базы до обновления — нужен для сравнения после прогона
            conn = get_connection()
            try:
                print('Срез базы до обновления:')
                for row in count_by_network(conn):
                    print(f"  {row['shop_name']}: {row['cnt']}")
                fp = data_fingerprint(conn)
                print(f"  Всего: {fp['cnt']}, отпечаток: {fp['fingerprint']}")
            finally:
                conn.close()

            print('Парсинг данных с сайтов...')
            all_data = get_discounts()

            # сколько записей вернула каждая сеть — видно, кто сломался
            parsed_counts = {}
            for item in all_data:
                name = item.get('shop_name', 'Unknown')
                parsed_counts[name] = parsed_counts.get(name, 0) + 1
            print('Получено парсером по сетям:')
            for name in sorted(parsed_counts):
                print(f'  {name}: {parsed_counts[name]}')

            if all_data:
                save_to_db(all_data)

                conn = get_connection()
                try:
                    print('Срез базы после обновления:')
                    for row in count_by_network(conn):
                        print(f"  {row['shop_name']}: {row['cnt']}")
                    fp = data_fingerprint(conn)
                    print(f"  Всего: {fp['cnt']}, отпечаток: {fp['fingerprint']}")
                finally:
                    conn.close()
            else:
                print('Парсинг не удался или список пуст.')
        finally:
            print(f'Лог прогона сохранён: {log_path}')
