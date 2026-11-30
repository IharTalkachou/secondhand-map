'''
Подключение к локальной базе PostgreSQL.

Строка подключения берётся из переменной окружения DATABASE_URL
(можно задать в файле .env, см. .env.example).
'''

import os

import psycopg
from dotenv import load_dotenv
from psycopg.conninfo import conninfo_to_dict, make_conninfo
from psycopg.rows import dict_row

load_dotenv()

DATABASE_URL = os.getenv(
    'DATABASE_URL',
    'postgresql://postgres@localhost:5432/secondhand_map'
)


def get_connection():
    '''Возвращает новое соединение с PostgreSQL. Строки — в виде словарей.'''
    return psycopg.connect(DATABASE_URL, row_factory=dict_row)


def ensure_database():
    '''
    Создаёт базу данных, если её ещё нет.
    Для этого используется служебная база postgres на том же сервере.
    '''
    params = conninfo_to_dict(DATABASE_URL)
    dbname = params.get('dbname', 'secondhand_map')
    admin_url = make_conninfo(**{**params, 'dbname': 'postgres'})

    # Подключаемся к служебной базе postgres и проверяем наличие целевой БД.
    # Так проверка не зависит от локали сообщений сервера.
    with psycopg.connect(admin_url, autocommit=True) as conn:
        exists = conn.execute(
            'SELECT 1 FROM pg_database WHERE datname = %s',
            (dbname,)
        ).fetchone()

        if not exists:
            quoted_dbname = '"' + dbname.replace('"', '""') + '"'
            conn.execute(f'CREATE DATABASE {quoted_dbname}')
            print(f'Создана база данных: {dbname}')
