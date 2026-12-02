"""Сборка локального QGIS-проекта «Карта секонд-хендов Беларуси» (Этап A).

Скрипт запускается Python'ом из состава QGIS (PyQGIS), а не из venv проекта:

    "C:\\Program Files\\QGIS 3.42.3\\bin\\python-qgis.bat" qgis\\build_project.py

Что делает:
    1. Читает DATABASE_URL из .env в корне проекта.
    2. Создаёт (или обновляет) QGIS auth-конфиг с логином/паролем PostgreSQL,
       чтобы пароль не попадал в файл проекта.
    3. Подключает слой public.shops (geometry Point, 4326) из PostGIS.
    4. Настраивает стиль: форма значка по сети, цвет по полю color.
    5. Включает подписи (адрес + акция), алиасы полей, display expression,
       map tip и метаданные с attribution OSM/Nominatim.
    6. Добавляет подложку OpenStreetMap, сохраняет qgis/secondhand_local.qgz
       и отдельный стиль qgis/secondhand_shops.qml.

Пароль из .env в файлы проекта не записывается.
"""

from __future__ import annotations

import os
import re
import sys
import traceback
import zipfile
from pathlib import Path
from urllib.parse import unquote, urlparse

from qgis.core import (
    QgsApplication,
    QgsAuthMethodConfig,
    QgsCategorizedSymbolRenderer,
    QgsCoordinateReferenceSystem,
    QgsDataSourceUri,
    QgsLayerMetadata,
    QgsMarkerSymbol,
    QgsPalLayerSettings,
    QgsProject,
    QgsProperty,
    QgsRasterLayer,
    QgsRendererCategory,
    QgsSymbolLayer,
    QgsSvgMarkerSymbolLayer,
    QgsTextBufferSettings,
    QgsTextFormat,
    QgsUnitTypes,
    QgsVectorLayer,
    QgsVectorLayerSimpleLabeling,
)
from qgis.PyQt.QtCore import QCoreApplication
from qgis.PyQt.QtGui import QColor, QFont

ROOT = Path(__file__).resolve().parent.parent
QGIS_DIR = ROOT / "qgis"
PROJECT_PATH = QGIS_DIR / "secondhand_local.qgz"
STYLE_PATH = QGIS_DIR / "secondhand_shops.qml"
ICON_DIR = QGIS_DIR / "icons"

# SVG-иконки сетей
ICONS = {
    "МодаМакс": ICON_DIR / "modamax.svg",
    "ЭкономСити": ICON_DIR / "econom.svg",
    "Адзенне": ICON_DIR / "adzenne.svg",
    "Мегахенд": ICON_DIR / "megahend.svg",
    "Happy Hand": ICON_DIR / "happyhand.svg",
    "Э-Класс": ICON_DIR / "eclass.svg",
    "the ШМОТКИ": ICON_DIR / "shmotki.svg",
}

AUTH_NAME = "secondhand_map (локальный пилот)"
LAYER_TITLE = "Магазины second-hand"

# Цвет индикатора выгодности: green — выгодно, orange — средне,
# red — дорого/малая скидка, gray — скидка не распознана.
COLOR_EXPR = (
    "CASE "
    "WHEN \"color\" = 'green' THEN color_rgba(46, 125, 50, 255) "
    "WHEN \"color\" = 'orange' THEN color_rgba(239, 108, 0, 255) "
    "WHEN \"color\" = 'red' THEN color_rgba(198, 40, 40, 255) "
    "ELSE color_rgba(117, 117, 117, 255) "
    "END"
)

LABEL_EXPR = (
    "\"address\" "
    "|| CASE WHEN coalesce(\"discount\", '') <> '' "
    "THEN char(10) || \"discount\" ELSE '' END"
)

# Цвет подписи по выгодности предложения
LABEL_COLOR_EXPR = (
    "CASE "
    "WHEN \"color\" = 'green' THEN '#1B5E20' "
    "WHEN \"color\" = 'orange' THEN '#D84315' "
    "WHEN \"color\" = 'red' THEN '#B71C1C' "
    "ELSE '#37474F' END"
)

FIELD_ALIASES = {
    "id": "ID",
    "shop_name": "Сеть",
    "address": "Адрес",
    "city": "Город",
    "discount": "Акция / скидка",
    "color": "Выгодность (цвет)",
    "discount_kind": "Тип скидки",
    "discount_value": "Значение скидки",
    "discount_percent": "Скидка, %",
    "lat": "Широта",
    "lon": "Долгота",
    "is_active": "Активен",
    "source_url": "Источник",
    "first_seen_at": "Впервые обнаружен",
    "last_seen_at": "Последняя проверка",
    "changed_at": "Изменено",
    "deactivated_at": "Деактивирован",
    "needs_geocode": "Нужен геокодинг",
    "updated_at": "Обновлено",
    "geom": "Геометрия",
}


def log(message: str) -> None:
    """Печатает шаг сборки в stdout."""
    print(f"[build] {message}", flush=True)


def read_database_url() -> dict:
    """Достаёт параметры подключения из DATABASE_URL в .env.

    Возвращает словарь host/port/dbname/user/password. Пароль нигде не
    логируется и не сохраняется в файлы проекта.
    """
    env_path = ROOT / ".env"
    if not env_path.exists():
        raise SystemExit(f"Не найден {env_path}: нужна строка DATABASE_URL")

    url = None
    for line in env_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line.startswith("DATABASE_URL="):
            url = line.split("=", 1)[1].strip().strip('"').strip("'")
            break
    if not url:
        raise SystemExit("В .env нет DATABASE_URL")

    parsed = urlparse(url)
    if parsed.scheme not in ("postgres", "postgresql"):
        raise SystemExit(f"Ожидается postgresql:// в DATABASE_URL, получено: {parsed.scheme}")

    return {
        "host": parsed.hostname or "localhost",
        "port": parsed.port or 5432,
        "dbname": (parsed.path or "").lstrip("/"),
        "user": unquote(parsed.username or "postgres"),
        "password": unquote(parsed.password or ""),
    }


def auth_result(result):
    """Приводит ответ auth manager к паре (успех, конфиг).

    В QGIS 3.42 методы возвращают кортеж (bool, QgsAuthMethodConfig),
    в более старых версиях — просто bool.
    """
    if isinstance(result, tuple):
        return bool(result[0]), (result[1] if len(result) > 1 else None)
    return bool(result), None


def store_auth_config(params: dict) -> str | None:
    """Сохраняет логин/пароль PostgreSQL в QGIS auth manager.

    Возвращает id конфига или None, если сохранить не удалось (например,
    в профиле QGIS задан мастер-пароль). В проекте останется только ссылка
    authcfg, сам пароль хранится в профиле QGIS пользователя.
    """
    manager = QgsApplication.authManager()

    # Удаляем старый конфиг с тем же именем, чтобы не копить дубликаты.
    for config_id in manager.configIds():
        existing = QgsAuthMethodConfig()
        ok, loaded = auth_result(manager.loadAuthenticationConfig(config_id, existing, True))
        if ok and loaded is not None and loaded.name() == AUTH_NAME:
            manager.removeAuthenticationConfig(config_id)

    config = QgsAuthMethodConfig()
    config.setName(AUTH_NAME)
    config.setMethod("Basic")
    config.setConfig("username", params["user"])
    config.setConfig("password", params["password"])
    ok, stored = auth_result(manager.storeAuthenticationConfig(config))
    if not ok:
        log("не удалось сохранить auth-конфиг (в профиле QGIS мастер-пароль?)")
        return None

    # id конфига выдаёт сам менеджер: он есть либо в возвращённом объекте,
    # либо в исходном конфиге, либо ищем конфиг по имени.
    authcfg = (stored.id() if stored is not None else "") or config.id()
    if not authcfg:
        for config_id in manager.configIds():
            candidate = QgsAuthMethodConfig()
            ok, loaded = auth_result(manager.loadAuthenticationConfig(config_id, candidate, True))
            if ok and loaded is not None and loaded.name() == AUTH_NAME:
                authcfg = config_id
                break
    if not authcfg:
        log("не удалось получить id auth-конфига QGIS")
        return None

    log(f"auth-конфиг сохранён: {authcfg}")
    return authcfg


def build_layer(params: dict, authcfg: str | None) -> QgsVectorLayer:
    """Создаёт векторный слой public.shops из PostGIS.

    Если authcfg передан, пароль берётся из профиля QGIS. Иначе пароль
    попадает в URI только в памяти и позже вырезается из файла проекта.
    """
    uri = QgsDataSourceUri()
    if authcfg:
        uri.setConnection(params["host"], str(params["port"]), params["dbname"], params["user"], "")
        uri.setAuthConfigId(authcfg)
    else:
        uri.setConnection(
            params["host"], str(params["port"]), params["dbname"], params["user"], params["password"]
        )
    uri.setSchema("public")
    uri.setTable("shops")
    uri.setGeometryColumn("geom")
    uri.setKeyColumn("id")
    uri.setSrid("4326")

    layer = QgsVectorLayer(uri.uri(False), LAYER_TITLE, "postgres")
    if not layer.isValid():
        raise SystemExit(f"Слой не загрузился. URI: {uri.uri(False)}")

    # На карте показываем только активные точки с координатами
    layer.setSubsetString('"is_active" AND "geom" IS NOT NULL')

    log(f"слой загружен, объектов: {layer.dataProvider().featureCount()}")
    return layer


def make_svg_symbol(path: Path, size: float = 4.8) -> QgsMarkerSymbol:
    """Создаёт маркер из SVG-иконки сети."""
    layer = QgsSvgMarkerSymbolLayer(str(path), size)
    layer.setFixedAspectRatio(True)
    return QgsMarkerSymbol([layer])


def apply_style(layer: QgsVectorLayer) -> None:
    """Настраивает стиль: SVG-иконка своей сети для каждой точки."""
    categories = [
        QgsRendererCategory(name, make_svg_symbol(path), name)
        for name, path in ICONS.items()
    ]
    renderer = QgsCategorizedSymbolRenderer("shop_name", categories)
    layer.setRenderer(renderer)
    log(f"стиль применён: SVG-иконки сетей ({', '.join(ICONS)})")


def apply_labels(layer: QgsVectorLayer) -> None:
    """Включает подписи «адрес + акция» с цветом по выгодности.

    Подписи показываются только при масштабе крупнее 1:100000.
    """
    text_format = QgsTextFormat()
    text_format.setFont(QFont("Segoe UI", 9, QFont.Bold))
    text_format.setSize(9)
    text_format.setSizeUnit(QgsUnitTypes.RenderPoints)
    text_format.setColor(QColor("#37474F"))

    buffer = QgsTextBufferSettings()
    buffer.setEnabled(True)
    buffer.setSize(1.4)
    buffer.setColor(QColor("#ffffff"))
    text_format.setBuffer(buffer)

    settings = QgsPalLayerSettings()
    settings.fieldName = LABEL_EXPR
    settings.isExpression = True
    settings.setFormat(text_format)
    try:
        settings.placement = QgsPalLayerSettings.Placement.AroundPoint
    except AttributeError:
        settings.placement = QgsPalLayerSettings.AroundPoint
    try:
        settings.dist = 1.2
    except Exception:  # noqa: BLE001 — свойство зависит от версии QGIS
        pass

    # Подпись подкрашивается по выгодности предложения
    settings.dataDefinedProperties().setProperty(
        QgsPalLayerSettings.Color,
        QgsProperty.fromExpression(LABEL_COLOR_EXPR),
    )

    # Показывать только крупнее 1:100000 (при приближении)
    settings.scaleVisibility = True
    settings.minimumScale = 100000.0
    settings.maximumScale = 0.0

    layer.setLabeling(QgsVectorLayerSimpleLabeling(settings))
    layer.setLabelsEnabled(True)
    log("подписи включены: цвет по выгодности, масштаб крупнее 1:100000")


def apply_aliases_and_tips(layer: QgsVectorLayer) -> None:
    """Задаёт русские алиасы полей, display expression и map tip."""
    fields = layer.fields()
    for name, alias in FIELD_ALIASES.items():
        index = fields.indexFromName(name)
        if index >= 0:
            layer.setFieldAlias(index, alias)

    layer.setDisplayExpression("\"shop_name\" || ' — ' || \"address\"")
    layer.setMapTipTemplate(
        "<b>[% \"shop_name\" %]</b><br>"
        "[% \"address\" %]<br>"
        "<i>[% \"discount\" %]</i><br>"
        "Выгодность: [% \"color\" %]<br>"
        "Обновлено: [% format_date(\"updated_at\", 'dd.MM.yyyy HH:mm') %]"
    )
    log("алиасы полей и карточка-подсказка заданы")


def apply_metadata(layer: QgsVectorLayer) -> None:
    """Заполняет метаданные слоя и attribution."""
    metadata = QgsLayerMetadata()
    metadata.setIdentifier("secondhand_map.public.shops")
    metadata.setTitle("Магазины second-hand Беларуси")
    metadata.setAbstract(
        "Магазины сетей second-hand с адресами, действующими акциями и цветовым "
        "индикатором выгодности: green — выгодно, orange — средне, red — дорого, "
        "gray — скидка не распознана. Данные парсеров сетей, координаты получены "
        "геокодированием через Nominatim (OpenStreetMap). "
        "Attribution: © OpenStreetMap contributors (Nominatim), "
        "https://www.openstreetmap.org/copyright"
    )
    try:
        metadata.setKeywords(
            {
                "": ["second-hand", "Беларусь", "Минск", "скидки", "ЭкономСити", "Адзенне"],
                "gmd:topicCategory": ["Selling and buying of goods and services"],
            }
        )
    except Exception:  # noqa: BLE001 — структура keywords зависит от версии
        log("не удалось задать keywords слоя (пропущено)")

    for setter, value in (
        (
            "setRights",
            [
                "Магазины и акции: сайты сетей.",
                "Геокодирование адресов: © OpenStreetMap contributors (Nominatim), ODbL.",
                "https://www.openstreetmap.org/copyright",
            ],
        ),
    ):
        try:
            getattr(metadata, setter)(value)
        except Exception:  # noqa: BLE001 — набор полей зависит от версии
            log(f"метаданное {setter} недоступно (пропущено)")

    layer.setMetadata(metadata)
    log("метаданные слоя заданы")


def add_basemap(project: QgsProject) -> QgsRasterLayer | None:
    """Добавляет растровую подложку OpenStreetMap (нужен интернет)."""
    url = "type=xyz&url=https://tile.openstreetmap.org/%7Bz%7D/%7Bx%7D/%7By%7D.png&zmin=0&zmax=19"
    raster = QgsRasterLayer(url, "OpenStreetMap", "wms")
    if not raster.isValid():
        log("подложка OSM недоступна (пропущена)")
        return None

    project.addMapLayer(raster, False)
    root = project.layerTreeRoot()
    root.addLayer(raster)
    log("подложка OpenStreetMap добавлена")
    return raster


def save_style(layer: QgsVectorLayer) -> None:
    """Сохраняет стиль слоя отдельным .qml для будущих проектов."""
    result = layer.saveNamedStyle(str(STYLE_PATH))
    ok = result[0] if isinstance(result, tuple) else bool(result)
    if ok:
        log(f"стиль сохранён: {STYLE_PATH.relative_to(ROOT)}")
    else:
        log(f"не удалось сохранить стиль: {result}")


def sanitize_project(path: Path) -> None:
    """Вырезает пароль из datasource сохранённого проекта.

    Используется, когда auth-конфиг сохранить не удалось: при открытии QGIS
    запросит пароль, но в самом файле проекта его не будет.
    """
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        contents = {name: archive.read(name) for name in names}

    qgs_name = next((name for name in names if name.endswith(".qgs")), None)
    if not qgs_name:
        log("в проекте нет .qgs, очистка пароля пропущена")
        return

    text = contents[qgs_name].decode("utf-8")
    cleaned, removed = re.subn(r"password='(?:[^'\\]|\\.)*'", "", text)
    if not removed:
        log("пароль в проекте не найден")
        return
    contents[qgs_name] = cleaned.encode("utf-8")

    temp_path = path.with_name(path.name + ".tmp")
    with zipfile.ZipFile(temp_path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name in names:
            archive.writestr(name, contents[name])
    os.replace(temp_path, path)
    log(f"пароль удалён из проекта ({removed} вхождений), QGIS спросит его при открытии")


def main() -> int:
    """Собирает проект целиком."""
    if not QGIS_DIR.exists():
        QGIS_DIR.mkdir(parents=True)

    params = read_database_url()

    # Пишем auth-конфиг в тот же профиль, которым пользуется QGIS Desktop,
    # иначе сохранённый пароль не будет найден при открытии проекта.
    QCoreApplication.setOrganizationName("QGIS")
    QCoreApplication.setApplicationName("QGIS3")

    # QgsApplication должна быть создана до обращения к auth manager.
    app = QgsApplication([], False)
    app.initQgis()

    log(f"БД: {params['host']}:{params['port']}/{params['dbname']}, пользователь {params['user']}")
    authcfg = store_auth_config(params)
    layer = build_layer(params, authcfg)

    apply_style(layer)
    apply_labels(layer)
    apply_aliases_and_tips(layer)
    apply_metadata(layer)

    project = QgsProject.instance()
    project.clear()
    project.setTitle("Карта секонд-хендов Беларуси (локальный пилот)")
    project.setCrs(QgsCoordinateReferenceSystem("EPSG:3857"))

    project.addMapLayer(layer, False)
    root = project.layerTreeRoot()
    root.insertLayer(0, layer)
    add_basemap(project)

    save_style(layer)

    if not project.write(str(PROJECT_PATH)):
        raise SystemExit("QgsProject.write() вернул ошибку")
    log(f"проект сохранён: {PROJECT_PATH.relative_to(ROOT)}")

    # Проверяем, что проект читается обратно и слой на месте.
    check = QgsProject()
    if not check.read(str(PROJECT_PATH)):
        raise SystemExit("проект не читается обратно")
    shops = [lyr for lyr in check.mapLayers().values() if lyr.name() == LAYER_TITLE]
    if not shops:
        raise SystemExit("в сохранённом проекте нет слоя магазинов")
    saved = shops[0]
    alias = saved.fields().field(saved.fields().indexFromName("address")).alias()
    log(
        "проверка: слоёв {0}, категорий {1}, подписи {2}, алиас address = «{3}»".format(
            len(check.mapLayers()),
            len(saved.renderer().categories()) if hasattr(saved.renderer(), "categories") else "?",
            "вкл" if saved.labelsEnabled() else "выкл",
            alias,
        )
    )
    _ALIVE.extend([app, project, layer, check, saved])
    if authcfg is None:
        sanitize_project(PROJECT_PATH)
    return 0


# Держим объекты QGIS живыми до os._exit: их деструкторы на Windows
# иногда падают с access violation уже после успешной сборки.
_ALIVE: list = []


if __name__ == "__main__":
    try:
        exit_code = main()
    except SystemExit as exc:
        if exc.code not in (None, 0):
            print(f"[build] ошибка: {exc.code}", file=sys.stderr)
        exit_code = 0 if exc.code in (None, 0) else 1
    except Exception:  # noqa: BLE001 — печатаем traceback для диагностики
        traceback.print_exc()
        exit_code = 1

    sys.stdout.flush()
    sys.stderr.flush()
    # Штатная очистка QGIS на Windows иногда падает с access violation
    # уже после успешной сборки, поэтому завершаем процесс напрямую.
    os._exit(exit_code)
