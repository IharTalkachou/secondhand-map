'''
Импорт геокодированных точек из CSV в рабочую таблицу.

Ожидает файл, который создаёт scripts\\geocode_export.py:
    queue_id;shop_name;address;city;lat;lon;note

Строки без координат пропускаются (их можно догеокодировать и импортировать
позже). Для строк с координатами обновляются public.shops.lat/lon, точка
снимается с needs_geocode, в catalog.shop_changes пишется история, а запись
в catalog.geocode_queue получает статус done.

Пример:
    .\\venv\\Scripts\\python.exe scripts\\geocode_import.py --file exports\\geocode_queue.csv
    .\\venv\\Scripts\\python.exe scripts\\geocode_import.py --file exports\\geocode_queue.csv --dry-run
'''

import argparse
import csv
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from db import get_connection

# Беларусь: достаточный диапазон для проверки опечаток
LAT_MIN, LAT_MAX = 51.0, 56.6
LON_MIN, LON_MAX = 23.0, 32.6


def parse_coord(value, name):
    text = (value or "").strip().replace(",", ".")
    if not text:
        return None
    try:
        return float(text)
    except ValueError:
        raise ValueError(f"{name}: не число «{value}»")


def main():
    parser = argparse.ArgumentParser(description="Импорт геокодированных точек из CSV")
    parser.add_argument("--file", required=True, help="CSV из geocode_export.py")
    parser.add_argument("--dry-run", action="store_true", help="только показать, что изменится")
    args = parser.parse_args()

    path = Path(args.file)
    if not path.exists():
        raise SystemExit(f"Файл не найден: {path}")

    updated = 0
    skipped = 0
    errors = []

    with open(path, encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f, delimiter=";")
        rows = list(reader)

    with get_connection() as conn:
        for line_no, row in enumerate(rows, start=2):
            queue_id = (row.get("queue_id") or "").strip()
            if not queue_id:
                errors.append(f"строка {line_no}: нет queue_id")
                continue

            try:
                lat = parse_coord(row.get("lat"), "lat")
                lon = parse_coord(row.get("lon"), "lon")
            except ValueError as e:
                errors.append(f"строка {line_no}: {e}")
                continue

            if lat is None and lon is None:
                skipped += 1
                continue
            if lat is None or lon is None:
                errors.append(f"строка {line_no}: заполнена только одна координата")
                continue
            if not (LAT_MIN <= lat <= LAT_MAX and LON_MIN <= lon <= LON_MAX):
                errors.append(f"строка {line_no}: координаты вне Беларуси ({lat}, {lon})")
                continue

            queue_row = conn.execute(
                "SELECT shop_id, address FROM catalog.geocode_queue WHERE id = %s",
                (int(queue_id),),
            ).fetchone()
            if not queue_row:
                errors.append(f"строка {line_no}: queue_id={queue_id} не найден")
                continue

            shop = conn.execute(
                "SELECT id, lat, lon FROM public.shops WHERE id = %s",
                (queue_row["shop_id"],),
            ).fetchone()

            if args.dry_run:
                print(f"[dry-run] queue_id={queue_id}: {shop['lat']}, {shop['lon']} -> {lat}, {lon}")
                updated += 1
                continue

            conn.execute(
                """
                UPDATE public.shops
                SET lat = %s, lon = %s, needs_geocode = false,
                    changed_at = now(), updated_at = now()
                WHERE id = %s
                """,
                (lat, lon, shop["id"]),
            )
            conn.execute(
                "SELECT ingest.log_change(%s, NULL, 'lat', %s, %s)",
                (shop["id"], str(shop["lat"]), str(lat)),
            )
            conn.execute(
                "SELECT ingest.log_change(%s, NULL, 'lon', %s, %s)",
                (shop["id"], str(shop["lon"]), str(lon)),
            )
            conn.execute(
                """
                UPDATE catalog.geocode_queue
                SET status = 'done', geocoded_at = now()
                WHERE id = %s
                """,
                (int(queue_id),),
            )
            updated += 1

    print(f"Обновлено точек: {updated}")
    print(f"Пропущено без координат: {skipped}")
    if errors:
        print(f"Ошибок: {len(errors)}")
        for error in errors:
            print(f"  - {error}")
        sys.exit(1)


if __name__ == "__main__":
    main()
