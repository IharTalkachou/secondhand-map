'''
Одноразовый перенос данных из старой базы shops.db (SQLite) в PostgreSQL.

Запуск:
    python migrate_sqlite_to_pg.py

Повторный запуск безопасен: строки обновляются по паре (shop_name, address).
'''

import sqlite3

from database import init_db
from db import get_connection

SQLITE_DB = 'shops.db'


def migrate():
    init_db()

    src = sqlite3.connect(SQLITE_DB)
    src.row_factory = sqlite3.Row

    rows = src.execute('''
        SELECT shop_name, address, discount, color, lat, lon, updated_at
        FROM shops
        ORDER BY id
    ''').fetchall()
    src.close()

    if not rows:
        print('В shops.db нет данных — переносить нечего.')
        return

    with get_connection() as conn:
        for row in rows:
            conn.execute('''
                INSERT INTO shops (shop_name, address, discount, color, lat, lon, updated_at)
                VALUES (
                    %s, %s, %s, %s, %s, %s,
                    COALESCE(%s::timestamp AT TIME ZONE 'UTC', CURRENT_TIMESTAMP)
                )
                ON CONFLICT (shop_name, address) DO UPDATE
                SET discount = EXCLUDED.discount,
                    color = EXCLUDED.color,
                    updated_at = EXCLUDED.updated_at
            ''', (
                row['shop_name'],
                row['address'],
                row['discount'],
                row['color'],
                row['lat'],
                row['lon'],
                row['updated_at'],
            ))

    print(f'Перенесено строк из SQLite: {len(rows)}')


if __name__ == '__main__':
    migrate()
