"""Сравнение времени одинаковых аналитических запросов в PostgreSQL и ClickHouse.

Запуск: python bench/bench.py   (результат печатается и сохраняется в bench/results.md)
Каждый запрос выполняется RUNS раз, берется медиана.
"""
import os
import statistics
import time
from pathlib import Path

import clickhouse_connect
import psycopg

RUNS = 5
PG_DSN = os.environ.get("PG_DSN", "postgresql://warehouse:warehouse@localhost:5432/warehouse")

# название: (PostgreSQL по OLTP-таблицам, ClickHouse по факту DWH, ClickHouse по витрине или None)
QUERIES = {
    "1. Оборот по месяцам и типам движений": (
        """SELECT date_trunc('month', moved_at), movement_type, count(*), sum(qty), sum(qty * price)
           FROM stock_movements GROUP BY 1, 2 ORDER BY 1, 2""",
        """SELECT toStartOfMonth(date) AS m, movement_type, count(), sum(qty), sum(amount)
           FROM dwh.fact_movement FINAL GROUP BY m, movement_type ORDER BY m, movement_type""",
        """SELECT toStartOfMonth(date) AS m, sum(operations), sum(qty_received), sum(qty_shipped),
                  sum(amount_received), sum(amount_shipped)
           FROM mart.turnover_daily GROUP BY m ORDER BY m""",
    ),
    "2. Топ-10 товаров по выручке": (
        """SELECT p.name, sum(m.qty * m.price) AS revenue
           FROM stock_movements m JOIN products p ON p.id = m.product_id
           WHERE m.movement_type = 'shipment' GROUP BY p.name ORDER BY revenue DESC LIMIT 10""",
        """SELECT p.name, sum(f.amount) AS revenue
           FROM dwh.fact_movement AS f FINAL
           JOIN (SELECT product_id, name FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
           WHERE f.movement_type = 'shipment' GROUP BY p.name ORDER BY revenue DESC LIMIT 10""",
        """SELECT p.name, sum(t.amount_shipped) AS revenue
           FROM mart.turnover_daily AS t
           JOIN (SELECT product_id, name FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
           GROUP BY p.name ORDER BY revenue DESC LIMIT 10""",
    ),
    "3. Выручка по категориям и кварталам": (
        """SELECT c.name, date_trunc('quarter', m.moved_at), sum(m.qty * m.price)
           FROM stock_movements m JOIN products p ON p.id = m.product_id JOIN categories c ON c.id = p.category_id
           WHERE m.movement_type = 'shipment' GROUP BY 1, 2 ORDER BY 1, 2""",
        """SELECT p.category, toStartOfQuarter(f.date) AS q, sum(f.amount)
           FROM dwh.fact_movement AS f FINAL
           JOIN (SELECT product_id, category FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
           WHERE f.movement_type = 'shipment' GROUP BY p.category, q ORDER BY p.category, q""",
        """SELECT p.category, toStartOfQuarter(t.date) AS q, sum(t.amount_shipped)
           FROM mart.turnover_daily AS t
           JOIN (SELECT product_id, category FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
           GROUP BY p.category, q ORDER BY p.category, q""",
    ),
    "4. Остаток по дням нарастающим итогом (оконная функция)": (
        """SELECT day, sum(delta) OVER (ORDER BY day)
           FROM (SELECT moved_at::date AS day,
                        sum(CASE WHEN movement_type IN ('receipt', 'transfer_in') THEN qty ELSE -qty END) AS delta
                 FROM stock_movements GROUP BY 1) d ORDER BY day""",
        """SELECT date, sum(delta) OVER (ORDER BY date)
           FROM (SELECT date, sum(qty_signed) AS delta FROM dwh.fact_movement FINAL GROUP BY date) ORDER BY date""",
        "SELECT date, sum(closing_qty) FROM mart.stock_daily GROUP BY date ORDER BY date",
    ),
    "5. Движения одного товара на одном складе за месяц (точечный запрос)": (
        """SELECT count(*), sum(qty) FROM stock_movements
           WHERE product_id = 42 AND warehouse_id = 1 AND moved_at >= '2025-06-01' AND moved_at < '2025-07-01'""",
        """SELECT count(), sum(qty) FROM dwh.fact_movement FINAL
           WHERE product_id = 42 AND warehouse_id = 1 AND moved_at >= '2025-06-01' AND moved_at < '2025-07-01'""",
        None,
    ),
}


def median_ms(execute, query):
    times = []
    for _ in range(RUNS):
        start = time.perf_counter()
        execute(query)
        times.append((time.perf_counter() - start) * 1000)
    return statistics.median(times)


ch = clickhouse_connect.get_client(host=os.environ.get("CH_HOST", "localhost"), username="warehouse", password="warehouse")
pg = psycopg.connect(PG_DSN, autocommit=True)
pg.execute("ANALYZE")

rows = pg.execute("SELECT count(*) FROM stock_movements").fetchone()[0]
lines = [f"Движений в источнике: {rows}. Медиана из {RUNS} запусков, мс.", "",
         "| Запрос | PostgreSQL | ClickHouse, факт | ClickHouse, витрина | PG / CH факт |",
         "|---|---|---|---|---|"]
for name, (pg_sql, ch_sql, mart_sql) in QUERIES.items():
    t_pg = median_ms(lambda q: pg.execute(q).fetchall(), pg_sql)
    t_ch = median_ms(lambda q: ch.query(q).result_rows, ch_sql)
    t_mart = f"{median_ms(lambda q: ch.query(q).result_rows, mart_sql):.0f}" if mart_sql else "-"
    lines.append(f"| {name} | {t_pg:.0f} | {t_ch:.0f} | {t_mart} | x{t_pg / t_ch:.0f} |")

print("\n".join(lines))
(Path(__file__).parent / "results.md").write_text("\n".join(lines) + "\n")
