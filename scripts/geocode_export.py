'''
Экспорт очереди ручного геокодинга в CSV.

Берёт точки из catalog.geocode_queue со статусом pending/exported и пишет
файл с разделителем «;» в UTF-8 (BOM, чтобы Excel открывал кириллицу).
После экспорта строки помечаются статусом exported.

Пример:
    .\\venv\\Scripts\\python.exe scripts\\geocode_export.py
    .\\venv\\Scripts\\python.exe scripts\\geocode_export.py --out exports\\queue.csv
'''

import argparse
import csv
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from db import get_connection

FIELDS = ["queue_id", "shop_name", "address", "city", "lat", "lon", "note"]


def main():
    parser = argparse.ArgumentParser(description="Экспорт очереди геокодинга в CSV")
    parser.add_argument(
        "--out",
        default=str(ROOT / "exports" / "geocode_queue.csv"),
        help="путь к CSV-файлу",
    )
    args = parser.parse_args()

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    with get_connection() as conn:
        rows = conn.execute(
            """
            SELECT q.id, q.shop_name, q.address, q.city,
                   s.lat, s.lon, q.note
            FROM catalog.geocode_queue q
            JOIN public.shops s ON s.id = q.shop_id
            WHERE q.status IN ('pending', 'exported')
            ORDER BY q.id
            """
        ).fetchall()

        if not rows:
            print("Очередь геокодинга пуста.")
            return

        with open(out_path, "w", encoding="utf-8-sig", newline="") as f:
            writer = csv.writer(f, delimiter=";", lineterminator="\n")
            writer.writerow(FIELDS)
            for row in rows:
                writer.writerow([
                    row["id"],
                    row["shop_name"],
                    row["address"],
                    row["city"],
                    "" if row["lat"] is None else row["lat"],
                    "" if row["lon"] is None else row["lon"],
                    row["note"] or "",
                ])

        ids = [row["id"] for row in rows]
        conn.execute(
            """
            UPDATE catalog.geocode_queue
            SET status = 'exported', exported_at = now()
            WHERE id = ANY(%s)
            """,
            (ids,),
        )

    print(f"Экспортировано точек: {len(rows)}")
    print(f"Файл: {out_path}")
    print("Заполните lat/lon и импортируйте обратно: scripts\\geocode_import.py")


if __name__ == "__main__":
    main()
