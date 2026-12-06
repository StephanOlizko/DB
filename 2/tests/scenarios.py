"""Обязательные сценарии испытаний (п.14 задания). Запуск: python tests/scenarios.py

Пересоздает данные в обеих базах, прогоняет все сценарии и печатает PASS/FAIL.
"""
import os
import subprocess
import sys
from pathlib import Path

import clickhouse_connect
import psycopg

ROOT = Path(__file__).parent.parent
PG_DSN = os.environ.get("PG_DSN", "postgresql://warehouse:warehouse@localhost:5432/warehouse")
ch = clickhouse_connect.get_client(host=os.environ.get("CH_HOST", "localhost"), username="warehouse", password="warehouse")
failed = []


def run(script, *args, **env):
    print(f"\n$ {' '.join(f'{k}={v}' for k, v in env.items())} python {script} {' '.join(args)}".replace("$  ", "$ "))
    return subprocess.run([sys.executable, ROOT / script, *args], env={**os.environ, **env}).returncode


def pg(query):
    with psycopg.connect(PG_DSN) as conn:
        return conn.execute(query).fetchall()


def chq(query):
    return ch.query(query).result_rows


def check(name, ok, detail=""):
    print(f"  [{'PASS' if ok else 'FAIL'}] {name} {detail}")
    if not ok:
        failed.append(name)


def last_batch():
    return chq("SELECT batch_id, status, rows_read, rows_loaded, rows_rejected, watermark "
               "FROM etl.batch_log FINAL ORDER BY batch_id DESC LIMIT 1")[0]


def fact_state():
    return chq("SELECT count(), sum(qty), sum(amount) FROM dwh.fact_movement FINAL")[0]


def mart_state():
    return chq("SELECT sum(operations), sum(amount_shipped) FROM mart.turnover_daily")[0] + \
           chq("SELECT count(), sum(closing_qty) FROM mart.stock_daily")[0]


print("=== 1. Первичная генерация и Initial Load")
run("generator/generate.py", "init")
run("etl/etl.py", "setup")
check("ETL завершился успешно", run("etl/etl.py", "run") == 0)
source_rows = pg("SELECT count(*) FROM stock_movements")[0][0]
check("в факте столько же движений, сколько в источнике", fact_state()[0] == source_rows, f"({source_rows})")

print("\n=== 2. Повторный запуск без изменений в источнике")
facts, marts = fact_state(), mart_state()
run("etl/etl.py", "run")
check("ничего не прочитано", last_batch()[2] == 0)
check("факты не изменились", fact_state() == facts)
check("витрины не изменились", mart_state() == marts)

print("\n=== 3. Новая порция операций и Incremental Load")
run("generator/generate.py", "increment")
new_rows = pg("SELECT count(*) FROM stock_movements")[0][0] - source_rows
run("etl/etl.py", "run")
rows_read = last_batch()[2]
check("прочитаны только новые и измененные строки", new_rows < rows_read < new_rows + 100,
      f"(прочитано {rows_read}, новых движений {new_rows}, всего в источнике {source_rows + new_rows})")
check("новые движения появились в факте", fact_state()[0] == source_rows + new_rows)

print("\n=== 4. Изменение существующих данных")
changed = pg("SELECT count(*) FROM products WHERE modified_at > created_at")[0][0]
versions = chq("SELECT count() FROM dwh.dim_product WHERE product_sk % 1000 = 2")[0][0]
check("у измененных товаров появилась вторая версия (SCD2)", 0 < versions <= changed,
      f"(изменено строк {changed}, новых версий {versions})")
old_versions = chq("SELECT count() FROM dwh.fact_movement FINAL WHERE batch_id = 1 AND product_sk % 1000 != 1")[0][0]
check("старые движения остались на первой версии товара", old_versions == 0)
fixed = pg("SELECT id, price FROM stock_movements WHERE modified_at > created_at ORDER BY id")
in_fact = chq(f"SELECT movement_id, price FROM dwh.fact_movement FINAL "
              f"WHERE movement_id IN ({','.join(str(i) for i, _ in fixed)}) ORDER BY movement_id")
check("исправленные цены движений обновились в факте", len(fixed) > 0 and in_fact == fixed, f"({len(fixed)} движений)")
city = pg("SELECT id, city FROM suppliers WHERE modified_at > created_at")
check("город поставщика перезаписан (SCD1)", len(city) > 0 and all(
    chq(f"SELECT city FROM dwh.dim_supplier FINAL WHERE supplier_id = {i}")[0][0] == c for i, c in city))

print("\n=== 5. Некорректные данные попадают в quarantine")
facts = fact_state()
run("generator/generate.py", "dirty")
run("etl/etl.py", "run")
for source_id, reason in chq("SELECT source_id, reason FROM etl.quarantine FINAL ORDER BY source_id"):
    print(f"    {source_id}: {reason}")
check("все 7 плохих строк в карантине с причиной", last_batch()[4] == 7 and
      chq("SELECT uniqExact(reason) FROM etl.quarantine FINAL")[0][0] == 7)
check("в факт они не попали", fact_state() == facts)

print("\n=== 6. Частичный сбой ETL и повторный запуск")
run("generator/generate.py", "increment")
watermark = last_batch()[5]
code = run("etl/etl.py", "run", ETL_FAIL_AFTER="facts")
batch = last_batch()
check("сбой зафиксирован в журнале", code != 0 and batch[1] == "failed")
check("watermark не сдвинулся", batch[5] == watermark)
check("повторный запуск успешен", run("etl/etl.py", "run") == 0 and last_batch()[1] == "success")

print("\n=== 7. Отсутствие дублей после повторного запуска")
run("etl/etl.py", "run")
quarantined = [r[0] for r in chq("SELECT source_id FROM etl.quarantine FINAL WHERE source_table = 'stock_movements'")]
good = f"id NOT IN ({','.join(map(str, quarantined))})"
source_rows = pg(f"SELECT count(*) FROM stock_movements WHERE {good}")[0][0]
rows, unique = chq("SELECT count(), uniqExact(movement_id) FROM dwh.fact_movement FINAL")[0]
check("каждое движение в факте ровно один раз", rows == unique == source_rows, f"({rows})")

print("\n=== 8. Сверка агрегатов: источник, DWH, витрины")
source = pg(f"SELECT movement_type, count(*), sum(qty), sum(qty * price) FROM stock_movements WHERE {good} GROUP BY 1 ORDER BY 1")
dwh = chq("SELECT movement_type, count(), sum(qty), sum(amount) FROM dwh.fact_movement FINAL GROUP BY 1 ORDER BY 1")
for row in source:
    print(f"    {row[0]}: операций {row[1]}, количество {row[2]}, сумма {row[3]}")
check("источник = DWH по типам движений", source == dwh)
mart = chq("SELECT sum(qty_received), sum(qty_shipped), sum(qty_transfer_in), sum(qty_transfer_out), "
           "sum(amount_received), sum(amount_shipped), sum(operations) FROM mart.turnover_daily")[0]
by_type = {r[0]: r for r in dwh}
expected = (by_type["receipt"][2], by_type["shipment"][2], by_type["transfer_in"][2], by_type["transfer_out"][2],
            by_type["receipt"][3], by_type["shipment"][3], sum(r[1] for r in dwh))
check("DWH = витрина оборота", mart == expected)
source_stock = {(w, p): q for w, p, q in pg("SELECT warehouse_id, product_id, qty FROM stock WHERE qty != 0")}
mart_stock = {(w, p): q for w, p, q in chq("SELECT warehouse_id, product_id, closing_qty FROM mart.stock_daily "
                                           "WHERE date = (SELECT max(date) FROM mart.stock_daily) AND closing_qty != 0")}
check("остатки в источнике = витрина остатков", source_stock == mart_stock,
      f"({len(source_stock)} пар склад-товар, всего {sum(source_stock.values())} шт.)")

print("\n=== Журнал запусков")
for row in chq("SELECT batch_id, status, rows_read, rows_loaded, rows_rejected, error_message "
               "FROM etl.batch_log FINAL ORDER BY batch_id"):
    print("   ", *row)

print(f"\nИТОГ: {'все сценарии пройдены' if not failed else 'ОШИБКИ: ' + ', '.join(failed)}")
sys.exit(1 if failed else 0)
