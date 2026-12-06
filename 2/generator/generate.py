"""Генератор суррогатных данных склада.

  generate.py init       справочники и история за --days дней
  generate.py increment  следующие --days дней работы + изменения атрибутов
  generate.py dirty      несколько заведомо некорректных движений
"""
import argparse
import math
import os
import random
from collections import defaultdict
from datetime import date, datetime, time, timedelta
from itertools import accumulate

import psycopg

DSN = os.environ.get("PG_DSN", "postgresql://warehouse:warehouse@localhost:5432/warehouse")

# категория: (месяц пика спроса или None, товары)
CATEGORIES = {
    "Молочные продукты": (None, ["Молоко", "Кефир", "Сметана", "Творог", "Йогурт"]),
    "Напитки": (7, ["Вода", "Сок", "Лимонад", "Квас", "Морс"]),
    "Мороженое": (7, ["Пломбир", "Эскимо", "Рожок", "Сорбет", "Фруктовый лед"]),
    "Бакалея": (None, ["Рис", "Гречка", "Макароны", "Мука", "Сахар"]),
    "Кондитерские изделия": (12, ["Шоколад", "Печенье", "Конфеты", "Вафли", "Зефир"]),
    "Чай и кофе": (1, ["Чай черный", "Чай зеленый", "Кофе молотый", "Кофе растворимый", "Какао"]),
    "Консервы": (None, ["Тушенка", "Горошек", "Кукуруза", "Шпроты", "Фасоль"]),
    "Бытовая химия": (None, ["Стиральный порошок", "Средство для посуды", "Мыло", "Шампунь", "Чистящий гель"]),
    "Садовый инвентарь": (5, ["Лопата", "Грабли", "Лейка", "Секатор", "Шланг"]),
    "Зимние товары": (12, ["Антифриз", "Лопата снеговая", "Реагент", "Щетка для снега", "Гирлянда"]),
    "Канцтовары": (8, ["Тетрадь", "Ручка", "Карандаш", "Альбом", "Папка"]),
    "Корма для животных": (None, ["Корм для кошек", "Корм для собак", "Наполнитель", "Корм для птиц", "Лакомство"]),
}
BRANDS = ["Луговое", "Северный", "Домик", "Престиж", "Эконом", "Традиция", "Альфа", "Орион", "Маяк"]
CITIES = ["Москва", "Санкт-Петербург", "Казань", "Новосибирск", "Екатеринбург", "Самара", "Тверь", "Тула"]
WAREHOUSES = [("Склад Центральный", "Москва"), ("Склад Северный", "Санкт-Петербург"), ("Склад Волга", "Казань")]

PEAKS = {i: peak for i, (peak, _) in enumerate(CATEGORIES.values(), 1)}
ITEMS = [(item, cat) for cat, (_, items) in enumerate(CATEGORIES.values(), 1) for item in items]
MONTH_FACTOR = [0.9, 0.85, 0.95, 1.0, 1.05, 1.1, 1.0, 1.0, 1.05, 1.1, 1.2, 1.4]

# порядок важен для внешних ключей
COLS = {
    "receipts": "id, supplier_id, warehouse_id, received_at",
    "receipt_items": "receipt_id, product_id, qty, price",
    "shipments": "id, warehouse_id, customer, shipped_at",
    "shipment_items": "shipment_id, product_id, qty, price",
    "transfers": "id, from_warehouse_id, to_warehouse_id, product_id, qty, transferred_at",
    "stock_movements": "product_id, warehouse_id, movement_type, qty, price, moved_at, doc_type, doc_id",
}


class State:
    """Все, что генератору нужно помнить между операциями."""

    def __init__(self):
        self.products = {}             # id -> [цена, месяц пика]
        self.suppliers = []
        self.warehouses = []
        self.stock = defaultdict(int)  # (склад, товар) -> остаток
        self.last_id = {"receipts": 0, "shipments": 0, "transfers": 0}
        self.cum = {}                  # месяц -> (id товаров, накопленные веса)
        self.out = {t: [] for t in COLS}
        self.written = defaultdict(int)

    def new_id(self, table):
        self.last_id[table] += 1
        return self.last_id[table]


def make_product(i, rng):
    item, cat = ITEMS[(i - 1) % len(ITEMS)]
    name = f"{item} {BRANDS[(i - 1) // len(ITEMS) % len(BRANDS)]}"
    if i > len(ITEMS) * len(BRANDS):
        name += f" {i}"
    price = round(math.exp(rng.uniform(math.log(30), math.log(3000))), 2)
    return i, f"SKU-{i:05d}", name, cat, price


def popularity(product_id):
    # немного ходовых товаров и длинный хвост редких
    return 1 / (1 + product_id * 7919 % 499) ** 0.7


def season(peak, month):
    return 1 if peak is None else 1 + 0.7 * math.cos(2 * math.pi * (month - peak) / 12)


def supplier_factor(supplier_id):
    # у каждого поставщика свой уровень цен: от 0.90 до 1.10
    return 0.9 + supplier_id * 37 % 21 / 100


def pick(st, rng, month, k):
    if month not in st.cum:
        ids = list(st.products)
        st.cum[month] = ids, list(accumulate(popularity(i) * season(st.products[i][1], month) for i in ids))
    ids, cum = st.cum[month]
    return list(dict.fromkeys(rng.choices(ids, cum_weights=cum, k=k)))


def gen_day(rng, day, st, scale):
    k = scale * MONTH_FACTOR[day.month - 1] * (0.4 if day.weekday() >= 5 else 1)
    kinds = ["receipt"] * round(28 * k) + ["shipment"] * round(235 * k) + ["transfer"] * round(20 * k)
    rng.shuffle(kinds)
    start = datetime.combine(day, time(8))
    times = sorted(start + timedelta(seconds=rng.randrange(12 * 3600)) for _ in kinds)
    moves = st.out["stock_movements"]

    # события идут по времени, поэтому остаток никогда не уходит в минус
    for t, kind in zip(times, kinds):
        wh = rng.choice(st.warehouses)

        if kind == "receipt":
            supplier = rng.choice(st.suppliers)
            doc = st.new_id("receipts")
            st.out["receipts"].append((doc, supplier, wh, t))
            for p in pick(st, rng, day.month, rng.randint(4, 12)):
                qty = rng.randint(50, 200)
                price = round(st.products[p][0] * 0.7 * supplier_factor(supplier), 2)
                st.out["receipt_items"].append((doc, p, qty, price))
                moves.append((p, wh, "receipt", qty, price, t, "receipt", doc))
                st.stock[wh, p] += qty

        elif kind == "shipment":
            lines = []
            for p in pick(st, rng, day.month, rng.randint(2, 10)):
                qty = min(rng.randint(1, 40), st.stock[wh, p])
                if qty:
                    lines.append((p, qty))
            if not lines:
                continue
            doc = st.new_id("shipments")
            st.out["shipments"].append((doc, wh, f"ООО Клиент-{rng.randint(1, 300)}", t))
            for p, qty in lines:
                price = st.products[p][0]
                st.out["shipment_items"].append((doc, p, qty, price))
                moves.append((p, wh, "shipment", qty, price, t, "shipment", doc))
                st.stock[wh, p] -= qty

        else:
            to = rng.choice([w for w in st.warehouses if w != wh])
            p = pick(st, rng, day.month, 1)[0]
            qty = min(rng.randint(10, 100), st.stock[wh, p])
            if not qty:
                continue
            doc = st.new_id("transfers")
            price = round(st.products[p][0] * 0.7, 2)
            st.out["transfers"].append((doc, wh, to, p, qty, t))
            moves.append((p, wh, "transfer_out", qty, price, t, "transfer", doc))
            moves.append((p, to, "transfer_in", qty, price, t, "transfer", doc))
            st.stock[wh, p] -= qty
            st.stock[to, p] += qty


def flush(cur, st):
    for table, rows in st.out.items():
        if rows:
            with cur.copy(f"COPY {table} ({COLS[table]}) FROM STDIN") as copy:
                for row in rows:
                    copy.write_row(row)
            st.written[table] += len(rows)
            rows.clear()


def fix_sequences(cur):
    for table in ["categories", "products", "suppliers", "warehouses", "receipts", "shipments", "transfers"]:
        cur.execute(f"SELECT setval(pg_get_serial_sequence('{table}', 'id'), max(id)) FROM {table}")


def report(st):
    for table, n in st.written.items():
        print(f"  {table}: +{n}")


def init(args):
    rng = random.Random(args.seed)
    st = State()
    start = date.fromisoformat(args.start)

    with psycopg.connect(DSN) as conn, conn.cursor() as cur:
        cur.execute("TRUNCATE categories, products, suppliers, warehouses, receipts, receipt_items, shipments, "
                    "shipment_items, transfers, stock_movements, stock RESTART IDENTITY CASCADE")

        cur.executemany("INSERT INTO categories (id, name) VALUES (%s, %s)", list(enumerate(CATEGORIES, 1)))
        cur.executemany("INSERT INTO warehouses (id, name, city, opened_at) VALUES (%s, %s, %s, %s)",
                        [(i, name, city, start) for i, (name, city) in enumerate(WAREHOUSES, 1)])
        cur.executemany("INSERT INTO suppliers (id, name, city) VALUES (%s, %s, %s)",
                        [(i, f"ООО Поставщик-{i}", rng.choice(CITIES)) for i in range(1, 51)])
        products = [make_product(i, rng) for i in range(1, 501)]
        cur.executemany("INSERT INTO products (id, sku, name, category_id, price) VALUES (%s, %s, %s, %s, %s)", products)

        st.products = {i: [price, PEAKS[cat]] for i, _, _, cat, price in products}
        st.suppliers = list(range(1, 51))
        st.warehouses = list(range(1, len(WAREHOUSES) + 1))

        for n in range(args.days):
            day = start + timedelta(days=n)
            if day.day == 1 and n:
                # раз в месяц у части товаров меняется цена
                for p in st.products.values():
                    if rng.random() < 0.3:
                        p[0] = round(p[0] * rng.uniform(0.97, 1.06), 2)
                flush(cur, st)
            gen_day(rng, day, st, args.scale)
        flush(cur, st)

        cur.executemany("UPDATE products SET price = %s WHERE id = %s", [(p[0], i) for i, p in st.products.items()])
        with cur.copy("COPY stock (warehouse_id, product_id, qty) FROM STDIN") as copy:
            for (wh, p), qty in st.stock.items():
                copy.write_row((wh, p, qty))
        fix_sequences(cur)

    print(f"init: {args.days} дней с {start}")
    report(st)


def load_state(cur):
    st = State()
    cur.execute("SELECT id, price, category_id FROM products ORDER BY id")
    st.products = {i: [float(price), PEAKS[cat]] for i, price, cat in cur}
    st.suppliers = [r[0] for r in cur.execute("SELECT id FROM suppliers ORDER BY id")]
    st.warehouses = [r[0] for r in cur.execute("SELECT id FROM warehouses ORDER BY id")]
    for wh, p, qty in cur.execute("SELECT warehouse_id, product_id, qty FROM stock"):
        st.stock[wh, p] = qty
    for table in st.last_id:
        st.last_id[table] = cur.execute(f"SELECT coalesce(max(id), 0) FROM {table}").fetchone()[0]
    return st


def change_attributes(cur, st, rng):
    """Новые товары и правки существующих справочников."""
    ids = list(st.products)
    for i in range(max(ids) + 1, max(ids) + 4):
        product = make_product(i, rng)
        cur.execute("INSERT INTO products (id, sku, name, category_id, price) VALUES (%s, %s, %s, %s, %s)", product)
        st.products[i] = [product[4], PEAKS[product[3]]]

    for i in rng.sample(ids, 10):
        st.products[i][0] = round(st.products[i][0] * rng.uniform(0.9, 1.15), 2)
        cur.execute("UPDATE products SET price = %s WHERE id = %s", (st.products[i][0], i))

    for i in rng.sample(ids, 2):
        cat = rng.randint(1, len(CATEGORIES))
        st.products[i][1] = PEAKS[cat]
        cur.execute("UPDATE products SET category_id = %s WHERE id = %s", (cat, i))

    cur.execute("UPDATE suppliers SET city = %s WHERE id = %s", (rng.choice(CITIES), rng.choice(st.suppliers)))

    # исправление цены задним числом в нескольких старых движениях
    last = cur.execute("SELECT max(id) FROM stock_movements").fetchone()[0]
    cur.execute("UPDATE stock_movements SET price = round(price * 1.02, 2) WHERE id = ANY(%s) AND price > 0",
                (rng.sample(range(last - 5000, last - 100), 5),))
    print("  products: +3, цена изменена у 10, категория у 2; suppliers: город изменен у 1; "
          "stock_movements: цена исправлена у 5")


def increment(args):
    with psycopg.connect(DSN) as conn, conn.cursor() as cur:
        st = load_state(cur)
        last = cur.execute("SELECT max(moved_at)::date FROM stock_movements WHERE moved_at < now()").fetchone()[0]
        before = dict(st.stock)

        print(f"increment: {args.days} дн. после {last}")
        change_attributes(cur, st, random.Random(f"{args.seed}-{last}-attrs"))
        for n in range(1, args.days + 1):
            day = last + timedelta(days=n)
            gen_day(random.Random(f"{args.seed}-{day}"), day, st, args.scale)
        flush(cur, st)

        changed = [(wh, p, qty) for (wh, p), qty in st.stock.items() if before.get((wh, p)) != qty]
        cur.executemany("INSERT INTO stock (warehouse_id, product_id, qty) VALUES (%s, %s, %s) "
                        "ON CONFLICT (warehouse_id, product_id) DO UPDATE SET qty = EXCLUDED.qty", changed)
        fix_sequences(cur)
    report(st)


def dirty(args):
    """Некорректные движения: копии последнего поступления с одной ошибкой в каждой."""
    with psycopg.connect(DSN) as conn, conn.cursor() as cur:
        p, wh, qty, price, t, doc = cur.execute(
            "SELECT product_id, warehouse_id, qty, price, moved_at, doc_id FROM stock_movements "
            "WHERE movement_type = 'receipt' AND moved_at < now() ORDER BY id DESC LIMIT 1").fetchone()
        shipment = cur.execute("SELECT max(id) FROM shipments").fetchone()[0]
        rows = [
            (p, wh, "receipt", -5, price, t, "receipt", doc),                     # отрицательное количество
            (p, wh, "receipt", None, price, t, "receipt", doc),                   # пустое количество
            (p, wh, "receipt", 7, 0, t, "receipt", doc),                          # нулевая цена
            (p, wh, "receipt", 7, price, datetime(2035, 1, 1), "receipt", doc),   # дата в будущем
            (p, wh, "receipt", 7, price, t, "receipt", 999999999),                # несуществующий документ
            (p, wh, "receipt", qty, price, t, "receipt", doc),                    # дубль
            (p, wh, "shipment", 1000000, price, t, "shipment", shipment),         # отгрузка больше остатка
        ]
        cur.executemany(f"INSERT INTO stock_movements ({COLS['stock_movements']}) "
                        "VALUES (%s, %s, %s, %s, %s, %s, %s, %s)", rows)
    print(f"dirty: добавлено {len(rows)} некорректных движений")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["init", "increment", "dirty"])
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--scale", type=float, default=1.0, help="1.0 - около 1 млн движений за 730 дней")
    parser.add_argument("--days", type=int)
    parser.add_argument("--start", default="2024-01-01")
    args = parser.parse_args()
    if args.days is None:
        args.days = 730 if args.mode == "init" else 1
    {"init": init, "increment": increment, "dirty": dirty}[args.mode](args)
