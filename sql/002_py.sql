-- 002_py.sql
-- PL/Python-функции сбора и разбора. Скрипт идемпотентен.
--
-- Зависимости лежат в F:\secondhand-map\py313_libs (beautifulsoup4).
-- PostgreSQL 18 собран под Python 3.13; служба работает под NetworkService,
-- поэтому пользовательский site-packages недоступен и путь добавляется явно.

-- Загрузка страницы по HTTP(S). Возвращает JSON:
--   {status, url, body, bytes} или {error, status, url, body}
CREATE OR REPLACE FUNCTION py.fetch(
    url text,
    headers jsonb DEFAULT '{}'::jsonb,
    timeout_s integer DEFAULT 30
) RETURNS jsonb AS $$
import sys, json, ssl, gzip, urllib.request, urllib.error

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)

if isinstance(headers, str):
    hdr = json.loads(headers or '{}')
else:
    hdr = dict(headers or {})

req_headers = {
    'User-Agent': ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                   'AppleWebKit/537.36 (KHTML, like Gecko) '
                   'Chrome/120.0.0.0 Safari/537.36'),
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'ru,be;q=0.8,en;q=0.6',
}
req_headers.update({str(k): str(v) for k, v in hdr.items()})

max_bytes = 3 * 1024 * 1024
result = {'status': 0, 'url': url, 'body': '', 'bytes': 0}

try:
    request = urllib.request.Request(url, headers=req_headers)
    with urllib.request.urlopen(
        request, timeout=timeout_s, context=ssl.create_default_context()
    ) as response:
        data = response.read(max_bytes + 1)
        if len(data) > max_bytes:
            return json.dumps({
                'status': response.status, 'url': response.geturl(),
                'body': '', 'bytes': len(data),
                'error': 'response too large',
            }, ensure_ascii=False)
        encoding = response.headers.get_content_charset() or 'utf-8'
        result.update({
            'status': response.status,
            'url': response.geturl(),
            'body': data.decode(encoding, 'replace'),
            'bytes': len(data),
        })
except urllib.error.HTTPError as e:
    result.update({'status': e.code, 'error': 'HTTP %s' % e.code,
                   'body': e.read(200000).decode('utf-8', 'replace')})
except Exception as e:
    result.update({'error': '%s: %s' % (type(e).__name__, e)})

return json.dumps(result, ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Цвет точки по тексту предложения (перенос логики get_profit_color)
CREATE OR REPLACE FUNCTION py.color_for(discount text) RETURNS text AS $$
import re

text = (discount or '').lower()

if 'руб/кг' in text:
    prices = re.findall(r'(\d+[\.,]?\d*)', text)
    if prices:
        price = float(prices[0].replace(',', '.'))
        return 'green' if price < 30 else ('orange' if price < 60 else 'red')

if 'руб/вещь' in text:
    prices = re.findall(r'(\d+[\.,]?\d*)', text)
    if prices:
        price = float(prices[0].replace(',', '.'))
        return 'green' if price < 4 else ('orange' if price < 7 else 'red')

if '%' in text:
    percents = re.findall(r'(\d+)', text)
    if percents:
        value = int(percents[0])
        return 'green' if value > 50 else ('orange' if value > 20 else 'red')

return 'gray'
$$ LANGUAGE plpython3u;

-- Структурированная скидка: вид, значение, процент
CREATE OR REPLACE FUNCTION py.classify_discount(discount text) RETURNS jsonb AS $$
import re, json

text = (discount or '').lower()
numbers = re.findall(r'(\d+[\.,]?\d*)', text)
first = float(numbers[0].replace(',', '.')) if numbers else None

def result(kind, value=None, percent=None):
    return json.dumps({'kind': kind, 'value': value, 'percent': percent},
                      ensure_ascii=False)

if '%' in text and first is not None:
    return result('percent', first, first)
if 'руб/кг' in text and first is not None:
    return result('price_per_kg', first, None)
if ('руб' in text or 'р./' in text) and first is not None:
    return result('price', first, None)
return result('other', None, None)
$$ LANGUAGE plpython3u;

-- Город из адреса (каноническое название)
CREATE OR REPLACE FUNCTION py.city_of(address text) RETURNS text AS $$
import re

raw = (address or '').strip().lower().replace('ё', 'е')
raw = raw.replace('і', 'и').replace('i', 'и').replace('ў', 'у')
first = raw.split(',')[0].strip()
first = re.sub(r'^(г\.|город|г)\s*', '', first).strip()

known = {
    'минск': 'Минск',
    'молодечно': 'Молодечно',
    'солигорск': 'Солигорск',
    'борисов': 'Борисов',
    'витебск': 'Витебск',
    'гомель': 'Гомель',
    'гродно': 'Гродно',
    'брест': 'Брест',
    'могилев': 'Могилев',
}
if not first:
    return None
return known.get(first, first.capitalize())
$$ LANGUAGE plpython3u;

-- Нормализованный ключ адреса для сопоставления магазинов одного источника
CREATE OR REPLACE FUNCTION py.normalize_address(address text) RETURNS text AS $$
import re

if not address:
    return ''

text = address.strip().lower().replace('ё', 'е')
text = text.replace('і', 'и').replace('i', 'и').replace('ў', 'у')

# служебные слова убираем, чтобы «ул.» и «вул.» давали один ключ
text = re.sub(
    r'\b(?:г\.|город|ул\.|вул\.|улица|пр\.|пр-т|просп\.|проспект|тр-т|тракт|д\.|дом)\b',
    ' ', text)
# корпус/дробь приводим к единому виду: 18/1 == 18 к1
text = re.sub(r'(\d+)\s*[/\\]\s*(\d+)', r'\1к\2', text)
text = re.sub(r'(\d+)\s*(?:корп\.?|корпус|к)\s*(\d+)', r'\1к\2', text)
# оставляем только буквы и цифры
text = re.sub(r'[^0-9a-zа-я]+', '', text)
return text
$$ LANGUAGE plpython3u;

-- Разбор МодаМакс
CREATE OR REPLACE FUNCTION py.parse_modamax(html text) RETURNS jsonb AS $$
import sys, json, re
from urllib.parse import urljoin

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

BASE = 'https://modamax.by'
soup = BeautifulSoup(html or '', 'html.parser')
rows = soup.find_all('div', class_='PriceTable__row')
offers, skipped = [], []

for row in rows:
    try:
        link = row.find('a', class_='PriceTable__link')
        if not link:
            skipped.append({'address': None, 'reason': 'нет адреса в строке'})
            continue
        address = ' '.join(link.get_text(' ', strip=True).split())
        if not address:
            skipped.append({'address': None, 'reason': 'пустой адрес'})
            continue

        today = row.find('div', class_='PriceTable__col--today')
        discount = '-'
        if today:
            amount = today.find('div', class_='PriceTable__amount-numbers')
            if amount and amount.contents:
                rub = amount.contents[0].strip()
                coins_span = amount.find('span', class_='PriceTable__amount-coins')
                coins = coins_span.get_text(strip=True) if coins_span else '00'
                discount = '%s.%s руб/кг' % (rub, coins)
            else:
                icon = today.find('img')
                discount = icon.get('alt') if icon and icon.get('alt') else 'Спецпредложение'

        low = discount.lower()
        if 'не работает' in low or discount.strip() == '-':
            skipped.append({'address': address, 'reason': 'закрыт или нет предложения'})
            continue

        href = link.get('href') or ''
        offers.append({
            'address': address,
            'discount': ' '.join(discount.split()),
            'source_url': urljoin(BASE, href) if href else BASE + '/price/minsk',
        })
    except Exception as e:
        skipped.append({'address': None, 'reason': '%s: %s' % (type(e).__name__, e)})

return json.dumps({'offers': offers, 'skipped': skipped}, ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Разбор ЭкономСити
CREATE OR REPLACE FUNCTION py.parse_econom(html text) RETURNS jsonb AS $$
import sys, json
from urllib.parse import urljoin

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

BASE = 'https://secondhand.by'
soup = BeautifulSoup(html or '', 'html.parser')

legend = {}
for item in soup.find_all('div', class_='CalendarLegend__item'):
    img = item.find('img')
    title = item.find('div', class_='CalendarLegend__item-title')
    if img and title and img.get('src'):
        legend[img.get('src')] = title.get_text(strip=True)

container = soup.find('div', class_='price__cities')
if not container:
    return json.dumps({'offers': [], 'skipped': [],
                       'error': 'не найден блок адресов price__cities'}, ensure_ascii=False)

addresses = []
current_city = 'Минск'
for element in container.children:
    classes = element.get('class', []) if getattr(element, 'name', None) else []
    if element.name == 'div' and 'price__cities-title' in classes:
        current_city = element.get_text(strip=True)
    elif element.name == 'a' and 'price__city' in classes:
        street = ' '.join(element.get_text(' ', strip=True).split())
        addresses.append('%s, %s' % (current_city, street))

today_col = soup.find('div', class_='price__col--today')
if not today_col:
    return json.dumps({'offers': [], 'skipped': [],
                       'error': 'не найдена колонка price__col--today'}, ensure_ascii=False)

discounts = []
for cell in today_col.find_all('div', class_='price__cell'):
    main_text = cell.get_text(' ', strip=True)
    extra = []
    for img in cell.find_all('img'):
        if img.get('src') in legend:
            extra.append(legend[img.get('src')])
    full_text = ('%s %s' % (main_text, ' '.join(extra))).strip()
    discounts.append(' '.join(full_text.split()) or 'Предложений в магазине нет.')

if len(addresses) != len(discounts):
    return json.dumps({
        'offers': [], 'skipped': [],
        'error': 'число адресов (%d) не совпало с числом предложений (%d)'
                 % (len(addresses), len(discounts)),
    }, ensure_ascii=False)

offers, skipped = [], []
for address, discount in zip(addresses, discounts):
    city = address.split(',')[0].strip()
    city_norm = city.lower().replace('і', 'и').replace('i', 'и').replace('ў', 'у').replace('ё', 'е')
    if city_norm not in ('минск', 'мiнск'):
        skipped.append({'address': address, 'reason': 'не Минск'})
        continue
    if 'не работает' in discount.lower():
        skipped.append({'address': address, 'reason': 'магазин не работает'})
        continue
    offers.append({
        'address': address,
        'discount': discount,
        'source_url': BASE + '/promos',
    })

return json.dumps({'offers': offers, 'skipped': skipped}, ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Список магазинов Адзенне в Минске
CREATE OR REPLACE FUNCTION py.parse_adzenne_listing(html text) RETURNS jsonb AS $$
import sys, json
from urllib.parse import urljoin

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

BASE = 'https://second-hand.by'
soup = BeautifulSoup(html or '', 'html.parser')

links = []
in_minsk = False
for element in soup.find_all(['h3', 'h4']):
    text = element.get_text(strip=True)
    if element.name == 'h3':
        in_minsk = 'Мінск' in text
    elif element.name == 'h4' and in_minsk:
        if 'Крама па' in text or 'Крама на' in text:
            a_tag = element.find('a')
            if a_tag and a_tag.get('href'):
                raw_address = text.replace('Крама па ', '').replace('Крама на ', '')
                links.append({
                    'url': urljoin(BASE, a_tag['href']),
                    'address': 'Мiнск, %s' % raw_address.strip(),
                })

if not links:
    return json.dumps({'links': [], 'error': 'не найдено ни одной ссылки магазина'},
                      ensure_ascii=False)

return json.dumps({'links': links}, ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Сегодняшнее предложение со страницы магазина Адзенне
CREATE OR REPLACE FUNCTION py.parse_adzenne_shop(html text) RETURNS jsonb AS $$
import sys, json, re

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

soup = BeautifulSoup(html or '', 'html.parser')

if 'simcal' not in (html or ''):
    return json.dumps({'error': 'на странице нет календаря simcal'}, ensure_ascii=False)

EMOJI_MAP = {
    '🙂': 'Выходной день',
    '👵': 'День сеньора',
    'NEW!': 'Новое поступление',
}
EMOJI_RE = re.compile('[\U0001F000-\U0001FAFF\u2600-\u27BF\uFE0F]')

today_cell = soup.find('td', class_='simcal-today')
discount = ''

if today_cell is None:
    # календарь есть, но сегодняшней ячейки нет — магазин не теряем
    discount = 'Нет специальных предложений.'
elif 'simcal-today-has-events' in today_cell.get('class', []):
    events = []
    for title in today_cell.find_all(class_='simcal-event-title'):
        text = title.get_text(strip=True)
        if text in EMOJI_MAP:
            events.append('%s (%s)' % (text, EMOJI_MAP[text]))
        elif text:
            events.append(text)
    if events:
        discount = ' + '.join(events)
else:
    discount = 'Нет специальных предложений.'

raw_discount = discount
discount = EMOJI_RE.sub('', discount)
discount = ' '.join(discount.split())

return json.dumps({'discount': discount, 'raw_discount': raw_discount},
                  ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Список магазинов Мегахенд в Минске
CREATE OR REPLACE FUNCTION py.parse_megahend_listing(html text) RETURNS jsonb AS $$
import sys, json
from urllib.parse import urljoin

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

BASE = 'https://mega-hand.by'
soup = BeautifulSoup(html or '', 'html.parser')
links = []
seen = set()

for a_tag in soup.find_all('a', href=True):
    href = a_tag['href']
    if '/magaziny/' not in href:
        continue
    normal = href.rstrip('/')
    if normal.endswith('/magaziny') or normal.endswith('/magaziny/minsk'):
        continue
    # минские магазины: slug содержит -v-minske или lozhinskaya
    if '-v-minske' not in normal and 'lozhinskaya' not in normal:
        continue
    url = urljoin(BASE, href)
    if url in seen:
        continue
    seen.add(url)
    links.append({
        'url': url,
        'address': ' '.join(a_tag.get_text(' ', strip=True).split()),
    })

if not links:
    return json.dumps({'links': [], 'error': 'не найдены магазины Минска'},
                      ensure_ascii=False)

return json.dumps({'links': links}, ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Магазин Мегахенд: адрес и inline-календарь скидок
CREATE OR REPLACE FUNCTION py.parse_megahend_shop(html text) RETURNS jsonb AS $$
import sys, json, re

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

soup = BeautifulSoup(html or '', 'html.parser')
block = soup.select_one('div.top_shop_right')
if not block:
    return json.dumps({'error': 'не найден блок магазина top_shop_right'},
                      ensure_ascii=False)

text = ' '.join(block.get_text(' ', strip=True).split())
address = re.split(r'\s+(?:Ежедневно|В день|\+375|Тел)', text, maxsplit=1)[0]
address = re.sub(r'^г\.\s*', '', address)
address = address.replace('"', '').replace('«', '').replace('»', '')
address = re.split(
    r'\s+(?:ТЦ|ТРЦ|ТД|2-ой|2-й|3-й|цокольный|этаж)\b',
    address, flags=re.IGNORECASE)[0]
address = re.sub(r'\bд\.\s*', '', address)
address = re.sub(r'(\d+)\s*/\s*([А-Яа-яA-Za-z])', r'\1\2', address)
address = re.sub(r'\s+', ' ', address).strip(' ,')

if not address.lower().startswith('минск'):
    address = 'Минск, ' + address

offers = []
for script in soup.find_all('script'):
    content = script.string or script.get_text() or ''
    if 'eventCalendar' not in content:
        continue
    pattern = re.compile(
        r'\{\s*"date"\s*:\s*"(\d{4}-\d{2}-\d{2})[^"]*"\s*,\s*'
        r'"class"\s*:\s*"([^"]*)"\s*,\s*"skidka"\s*:\s*"([^"]*)"\s*\}',
        re.S)
    for match in pattern.finditer(content):
        offers.append({
            'date': match.group(1),
            'discount': match.group(3).strip(),
            'class': match.group(2).strip(),
        })
    break

if not offers:
    return json.dumps({'error': 'не найден календарь скидок'},
                      ensure_ascii=False)

return json.dumps({'address': address, 'offers': offers}, ensure_ascii=False)
$$ LANGUAGE plpython3u;


-- Вид события по тексту (для календарей и расписаний)
CREATE OR REPLACE FUNCTION py.event_kind(title text) RETURNS text AS $$
text = (title or '').strip().lower()
raw = title or ''
if 'new!' in text or 'новый товар' in text or 'завоз' in text:
    return 'new_goods'
if 'люкс' in text:
    return 'lux'
if 'сеньор' in text or '\U0001F475' in raw:
    return 'senior'
if 'выходной' in text or '\U0001F642' in raw:
    return 'weekend'
if '%' in text:
    return 'percent'
if 'руб' in text or 'р.' in text:
    return 'price'
return 'other'
$$ LANGUAGE plpython3u;

-- Календарь магазина Адзенне на месяц: дни и события
CREATE OR REPLACE FUNCTION py.parse_adzenne_calendar(html text) RETURNS jsonb AS $$
import sys, json, re

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

MONTHS = {
    'январь': 1, 'февраль': 2, 'март': 3, 'апрель': 4,
    'май': 5, 'июнь': 6, 'июль': 7, 'август': 8,
    'сентябрь': 9, 'октябрь': 10, 'ноябрь': 11, 'декабрь': 12,
}

soup = BeautifulSoup(html or '', 'html.parser')
month_node = soup.select_one('.simcal-current-month')
year_node = soup.select_one('.simcal-current-year')

if not month_node or not year_node:
    return json.dumps({'error': 'не найден заголовок календаря'}, ensure_ascii=False)

month_name = month_node.get_text(strip=True).strip().lower().replace('ё', 'е')
month = MONTHS.get(month_name)
try:
    year = int(year_node.get_text(strip=True))
except ValueError:
    return json.dumps({'error': 'не найден год календаря'}, ensure_ascii=False)

if not month:
    return json.dumps({'error': 'неизвестный месяц: %s' % month_name}, ensure_ascii=False)

days = {}
for cell in soup.select('td.simcal-day'):
    classes = cell.get('class', [])
    if 'simcal-day-void' in classes:
        continue
    day = None
    for name in classes:
        if name.startswith('simcal-day-') and name[11:].isdigit():
            day = int(name[11:])
            break
    if day is None:
        continue

    for title in cell.select('.simcal-event-title'):
        text = ' '.join(title.get_text(' ', strip=True).split())
        if not text:
            continue
        days.setdefault(day, [])
        if text not in days[day]:
            days[day].append(text)

return json.dumps({
    'month': month,
    'year': year,
    'days': [{'day': day, 'events': days[day]} for day in sorted(days)],
}, ensure_ascii=False)
$$ LANGUAGE plpython3u;

-- Расписание МодаМакс: дни нового товара и люкса по магазинам
CREATE OR REPLACE FUNCTION py.parse_modamax_events(html text) RETURNS jsonb AS $$
import sys, json, re

_LIBS = r'F:\secondhand-map\py313_libs'
if _LIBS not in sys.path:
    sys.path.insert(0, _LIBS)
from bs4 import BeautifulSoup

MONTHS = {
    'января': 1, 'февраля': 2, 'марта': 3, 'апреля': 4,
    'мая': 5, 'июня': 6, 'июля': 7, 'августа': 8,
    'сентября': 9, 'октября': 10, 'ноября': 11, 'декабря': 12,
}
WEEKDAYS = {
    'понедельник': 1, 'пн': 1,
    'вторник': 2, 'вт': 2,
    'среда': 3, 'среды': 3, 'ср': 3,
    'четверг': 4, 'чт': 4,
    'пятница': 5, 'пятницы': 5, 'пт': 5,
    'суббота': 6, 'субботы': 6, 'сб': 6,
    'воскресенье': 7, 'воскресенья': 7, 'вс': 7,
}

soup = BeautifulSoup(html or '', 'html.parser')
shops = []

for card in soup.select('div.ShopCard'):
    title_node = card.select_one('.ShopCard__title')
    if not title_node:
        continue
    address = ' '.join(title_node.get_text(' ', strip=True).split())
    events = []

    for tag in card.select('.ShopCard__tag'):
        classes = tag.get('class', [])
        text = ' '.join(tag.get_text(' ', strip=True).split())
        if not text:
            continue
        if 'ShopCard__tag--new' in classes:
            kind = 'new_goods'
        elif 'ShopCard__tag--lux' in classes:
            kind = 'lux'
        else:
            kind = 'other'

        month = None
        day = None
        weekday = None

        date_match = re.search(
            r'(\d{1,2})\s+(январ|феврал|март|апрел|ма[йя]|июн|июл|август|сентябр|октябр|ноябр|декабр)',
            text, re.IGNORECASE)
        if date_match:
            day = int(date_match.group(1))
            month_key = date_match.group(2).lower()
            for name, number in MONTHS.items():
                if name.startswith(month_key):
                    month = number
                    break
        else:
            weekday_match = re.search(
                r'(понедельник|вторник|сред[аы]|четверг|пятниц[аы]|суббот[аы]|воскресень[ея]|пн|вт|ср|чт|пт|сб|вс)\.?',
                text, re.IGNORECASE)
            if weekday_match:
                weekday = WEEKDAYS.get(weekday_match.group(1).lower())

        if (month and day) or weekday:
            events.append({
                'kind': kind,
                'title': text,
                'month': month,
                'day': day,
                'weekday': weekday,
            })

    if events:
        shops.append({'address': address, 'events': events})

return json.dumps({'shops': shops}, ensure_ascii=False)
$$ LANGUAGE plpython3u;

