-- Витрины пересчитываются целиком из DWH и атомарно подменяют старые.

-- Оборот: день x склад x товар
DROP TABLE IF EXISTS mart.turnover_daily_new;
CREATE TABLE mart.turnover_daily_new AS mart.turnover_daily;

INSERT INTO mart.turnover_daily_new
SELECT date, warehouse_id, product_id,
       sumIf(qty, movement_type = 'receipt'),
       sumIf(qty, movement_type = 'shipment') AS qty_shipped,
       sumIf(qty, movement_type = 'transfer_in'),
       sumIf(qty, movement_type = 'transfer_out'),
       sumIf(amount, movement_type = 'receipt'),
       sumIf(amount, movement_type = 'shipment') AS amount_shipped,
       if(qty_shipped > 0, amount_shipped / qty_shipped, 0),
       count()
FROM dwh.fact_movement FINAL
GROUP BY date, warehouse_id, product_id;

EXCHANGE TABLES mart.turnover_daily AND mart.turnover_daily_new;
DROP TABLE mart.turnover_daily_new;

-- Остатки: строка на каждый день от первого движения пары склад-товар.
-- Остаток на конец дня = накопленная сумма изменений.
-- Запас в днях = остаток / средняя отгрузка за последние 30 дней.
DROP TABLE IF EXISTS mart.stock_daily_new;
CREATE TABLE mart.stock_daily_new AS mart.stock_daily;

INSERT INTO mart.stock_daily_new
SELECT date, warehouse_id, product_id, qty_change,
       sum(qty_change) OVER w AS closing_qty,
       avg(qty_shipped) OVER (w ROWS BETWEEN 29 PRECEDING AND CURRENT ROW) AS avg_shipped_30d,
       if(avg_shipped_30d > 0, closing_qty / avg_shipped_30d, NULL)
FROM (
    SELECT d.date AS date, p.warehouse_id AS warehouse_id, p.product_id AS product_id,
           t.qty_received + t.qty_transfer_in - t.qty_shipped - t.qty_transfer_out AS qty_change,
           t.qty_shipped AS qty_shipped
    FROM (SELECT warehouse_id, product_id, min(date) AS first_date
          FROM mart.turnover_daily GROUP BY warehouse_id, product_id) AS p
    CROSS JOIN (SELECT date FROM dwh.dim_date
                WHERE date <= (SELECT max(date) FROM mart.turnover_daily)) AS d
    LEFT JOIN mart.turnover_daily AS t
        ON t.date = d.date AND t.warehouse_id = p.warehouse_id AND t.product_id = p.product_id
    WHERE d.date >= p.first_date
)
WINDOW w AS (PARTITION BY warehouse_id, product_id ORDER BY date);

EXCHANGE TABLES mart.stock_daily AND mart.stock_daily_new;
DROP TABLE mart.stock_daily_new
