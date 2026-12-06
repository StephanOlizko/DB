"""ETL: Postgres (склад) -> ClickHouse.

  etl.py setup  пересоздать базы ClickHouse (stg, dwh, mart, etl)
  etl.py run    один запуск загрузки

ETL_FAIL_AFTER=extract|dims|quality|facts|marts имитирует сбой после шага.
"""
import os
import sys
import time
from pathlib import Path

import clickhouse_connect
import psycopg

# обе базы хранят время в UTC, драйвер не должен сдвигать его на местный пояс
os.environ["TZ"] = "UTC"
time.tzset()

ROOT = Path(__file__).parent.parent
PG_DSN = os.environ.get("PG_DSN", "postgresql://warehouse:warehouse@localhost:5432/warehouse")
STEPS = ["dims", "quality", "facts", "marts"]

# Что забираем из источника. Колонки идут в порядке колонок stg-таблицы.
EXTRACT = {
    "products": """
        SELECT p.id, p.sku, p.name, c.name, p.price,
               greatest(p.modified_at, c.modified_at) AS modified_at
        FROM products p JOIN categories c ON c.id = p.category_id""",
    "suppliers": "SELECT id, name, city, modified_at FROM suppliers",
    "warehouses": "SELECT id, name, city, opened_at, modified_at FROM warehouses",
    # поставщик и признак существования документа определяются сразу в источнике
    "stock_movements": """
        SELECT m.id, m.product_id, m.warehouse_id, m.movement_type, m.qty, m.price, m.moved_at,
               m.doc_type, m.doc_id, r.supplier_id,
               coalesce(r.id, s.id, t.id) IS NOT NULL AS doc_found,
               m.created_at, m.modified_at
        FROM stock_movements m
        LEFT JOIN receipts r ON m.doc_type = 'receipt' AND r.id = m.doc_id
        LEFT JOIN shipments s ON m.doc_type = 'shipment' AND s.id = m.doc_id
        LEFT JOIN transfers t ON m.doc_type = 'transfer' AND t.id = m.doc_id""",
}


def connect():
    return clickhouse_connect.get_client(host=os.environ.get("CH_HOST", "localhost"),
                                         username="warehouse", password="warehouse")


def run_sql(ch, path, **params):
    lines = [line for line in path.read_text().splitlines() if not line.startswith("--")]
    for statement in "\n".join(lines).split(";"):
        if statement.strip():
            ch.command(statement, parameters=params)


def setup():
    ch = connect()
    for db in ["stg", "dwh", "mart", "etl"]:
        ch.command(f"DROP DATABASE IF EXISTS {db}")
    for path in sorted((ROOT / "dwh").glob("*.sql")):
        run_sql(ch, path)
    print("ClickHouse: базы stg, dwh, mart, etl созданы")


def log(ch, batch_id, started_at, status, watermark, rows_read=0, rows_loaded=0, rows_rejected=0, error=""):
    ch.command(
        """INSERT INTO etl.batch_log
               (batch_id, started_at, finished_at, status, rows_read, rows_loaded, rows_rejected, error_message, watermark)
           SELECT {batch_id:UInt32}, {started_at:DateTime}, if({status:String} = 'running', NULL, now()), {status:String},
                  {rows_read:UInt64}, {rows_loaded:UInt64}, {rows_rejected:UInt64},
                  {error:String}, {watermark:DateTime64(6)}""",
        parameters=dict(batch_id=batch_id, started_at=started_at, status=status, watermark=watermark,
                        rows_read=rows_read, rows_loaded=rows_loaded, rows_rejected=rows_rejected, error=error))


def extract(pg, ch, batch_id, lo, hi, extracted_at):
    """Читает из источника строки, измененные в окне (lo, hi], и кладет их в staging."""
    total = 0
    for table, query in EXTRACT.items():
        count = 0
        with pg.cursor(name=f"extract_{table}") as cur:
            cur.execute(f"SELECT * FROM ({query}) q WHERE modified_at > %s AND modified_at <= %s", (lo, hi))
            while rows := cur.fetchmany(100_000):
                ch.insert(f"stg.{table}", [row + (batch_id, extracted_at) for row in rows])
                count += len(rows)
        print(f"  extract {table}: {count}")
        total += count
    return total


def fail_point(step):
    if os.environ.get("ETL_FAIL_AFTER") == step:
        raise RuntimeError(f"имитация сбоя после шага {step}")


def run():
    ch = connect()
    batch_id = ch.command("SELECT max(batch_id) + 1 FROM etl.batch_log")
    # читаем с того места, где закончил последний успешный батч
    lo = ch.query("SELECT max(watermark) FROM etl.batch_log FINAL WHERE status = 'success'").first_row[0]
    started_at = ch.query("SELECT now()").first_row[0]

    # один снимок источника на весь батч
    with psycopg.connect(PG_DSN) as pg:
        pg.isolation_level = psycopg.IsolationLevel.REPEATABLE_READ
        hi = pg.execute("SELECT now()::timestamp").fetchone()[0]
        print(f"batch {batch_id}: окно ({lo}, {hi}]")
        log(ch, batch_id, started_at, "running", lo)
        rows_read = 0
        try:
            rows_read = extract(pg, ch, batch_id, lo, hi, started_at)
            fail_point("extract")
            for step in STEPS:
                run_sql(ch, ROOT / "etl" / "sql" / f"{step}.sql", batch_id=batch_id)
                fail_point(step)
        except Exception as e:
            # watermark не сдвигается: следующий запуск прочитает то же окно заново
            log(ch, batch_id, started_at, "failed", lo, rows_read, error=str(e))
            print(f"batch {batch_id}: FAILED: {e}")
            sys.exit(1)

    rejected = ch.command("SELECT count() FROM etl.quarantine WHERE batch_id = {b:UInt32}", parameters={"b": batch_id})
    log(ch, batch_id, started_at, "success", hi, rows_read, rows_read - rejected, rejected)
    print(f"batch {batch_id}: success, прочитано {rows_read}, загружено {rows_read - rejected}, в карантин {rejected}")


if __name__ == "__main__":
    {"setup": setup, "run": run}[sys.argv[1]]()
