'''
Импорт центров микрорайонов Минска в catalog.microdistricts.

Источник — data/minsk_microdistricts.geojson (точки из OpenStreetMap,
place=suburb/quarter/neighbourhood). Полигонов микрорайонов в открытых
данных нет, поэтому принадлежность магазина определяется по ближайшему
центру. Скрипт идемпотентен: повторный запуск обновляет координаты.

Пример:
    .\\venv\\Scripts\\python.exe scripts\\import_microdistricts.py --dry-run
    .\\venv\\Scripts\\python.exe scripts\\import_microdistricts.py
'''

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from db import get_connection

DEFAULT_FILE = ROOT / "data" / "minsk_microdistricts.geojson"


def main():
    parser = argparse.ArgumentParser(description="Импорт микрорайонов Минска")
    parser.add_argument("--file", default=str(DEFAULT_FILE), help="GeoJSON с точками")
    parser.add_argument("--dry-run", action="store_true", help="только показать данные")
    args = parser.parse_args()

    path = Path(args.file)
    if not path.exists():
        raise SystemExit(f"Файл не найден: {path}")

    data = json.loads(path.read_text(encoding="utf-8"))
    features = data.get("features", [])
    if not features:
        raise SystemExit("В файле нет объектов")

    rows = []
    for feature in features:
        props = feature.get("properties", {})
        name = props.get("name")
        lat = props.get("lat")
        lon = props.get("lon")
        if not name or lat is None or lon is None:
            print(f"Пропуск объекта без имени/координат: {props}")
            continue
        if not (51.0 <= float(lat) <= 56.6 and 23.0 <= float(lon) <= 32.6):
            print(f"Пропуск объекта вне Беларуси: {name} ({lat}, {lon})")
            continue
        rows.append((name, props.get("name_be"), props.get("osm_type"),
                     props.get("osm_id"), float(lat), float(lon)))

    if args.dry_run:
        for row in rows:
            print(row)
        print(f"Всего объектов: {len(rows)}")
        return

    with get_connection() as conn:
        for name, name_be, osm_type, osm_id, lat, lon in rows:
            conn.execute(
                """
                INSERT INTO catalog.microdistricts (name, name_be, osm_type, osm_id, lat, lon)
                VALUES (%s, %s, %s, %s, %s, %s)
                ON CONFLICT (name) DO UPDATE
                SET name_be = excluded.name_be,
                    osm_type = excluded.osm_type,
                    osm_id = excluded.osm_id,
                    lat = excluded.lat,
                    lon = excluded.lon
                """,
                (name, name_be, osm_type, osm_id, lat, lon),
            )

    print(f"Импортировано микрорайонов: {len(rows)}")


if __name__ == "__main__":
    main()
