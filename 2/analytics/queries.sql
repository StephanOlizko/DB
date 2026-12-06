-- Аналитические запросы к ClickHouse.
-- Запуск: podman exec -i warehouse-clickhouse-1 clickhouse-client -u warehouse --password warehouse -n --format PrettyCompactMonoBlock < analytics/queries.sql

-- 1. Самые ходовые товары: топ-10 по отгруженному количеству
SELECT p.name, p.category, sum(t.qty_shipped) AS shipped, sum(t.amount_shipped) AS revenue
FROM mart.turnover_daily AS t
JOIN (SELECT product_id, name, category FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
GROUP BY p.name, p.category
ORDER BY shipped DESC
LIMIT 10;

-- 2. Товары с минимальным оборотом за последние 90 дней (включая те, что не отгружались совсем)
WITH (SELECT max(date) FROM mart.turnover_daily) AS last_day
SELECT p.name, p.category, sum(t.qty_shipped) AS shipped_90d
FROM (SELECT product_id, name, category FROM dwh.v_dim_product WHERE is_current AND product_id != 0) AS p
LEFT JOIN mart.turnover_daily AS t ON t.product_id = p.product_id AND t.date > last_day - 90
GROUP BY p.name, p.category
ORDER BY shipped_90d
LIMIT 10;

-- 3. Динамика поступлений и отгрузок по месяцам с изменением к прошлому месяцу (оконная функция)
SELECT month, received, shipped,
       round((shipped / nullIf(lagInFrame(shipped) OVER (ORDER BY month), 0) - 1) * 100, 1) AS shipped_change_pct
FROM (
    SELECT toStartOfMonth(date) AS month, sum(qty_received) AS received, sum(qty_shipped) AS shipped
    FROM mart.turnover_daily
    GROUP BY month
)
ORDER BY month;

-- 4. Сезонность: доля каждого месяца в годовых отгрузках категории (оконная функция)
SELECT category, month_name,
       round(shipped / sum(shipped) OVER (PARTITION BY category) * 100, 1) AS share_pct
FROM (
    SELECT p.category AS category, d.month AS month, d.month_name AS month_name, sum(t.qty_shipped) AS shipped
    FROM mart.turnover_daily AS t
    JOIN dwh.dim_date AS d ON d.date = t.date
    JOIN (SELECT product_id, category FROM dwh.v_dim_product WHERE is_current) AS p ON p.product_id = t.product_id
    WHERE d.year = 2025
    GROUP BY category, month, month_name
)
WHERE category IN ('Мороженое', 'Зимние товары', 'Бакалея')
ORDER BY category, month;

-- 5. Средний объем операции по складам и типам движений
SELECT w.name AS warehouse, f.movement_type,
       count() AS operations, round(avg(f.qty), 1) AS avg_qty, round(avg(f.amount)) AS avg_amount
FROM dwh.fact_movement AS f FINAL
JOIN (SELECT warehouse_id, name FROM dwh.dim_warehouse FINAL) AS w USING (warehouse_id)
GROUP BY warehouse, f.movement_type
ORDER BY warehouse, f.movement_type;

-- 6. Изменение стоимости товаров: средняя цена отгрузки в первом и последнем месяце
SELECT p.name,
       round(argMin(price, month), 2) AS first_price,
       round(argMax(price, month), 2) AS last_price,
       round((last_price / first_price - 1) * 100, 1) AS change_pct
FROM (
    SELECT product_id, toStartOfMonth(date) AS month, sum(amount_shipped) / sum(qty_shipped) AS price
    FROM mart.turnover_daily
    WHERE qty_shipped > 0
    GROUP BY product_id, month
) AS m
JOIN (SELECT product_id, name FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
GROUP BY p.name
ORDER BY change_pct DESC
LIMIT 10;

-- 7. История версий товаров, у которых менялись атрибуты (SCD2)
SELECT product_id, product_sk, name, category, price, valid_from, valid_to, is_current
FROM dwh.v_dim_product
WHERE product_id IN (SELECT product_id FROM dwh.dim_product GROUP BY product_id HAVING count() > 1)
ORDER BY product_sk
LIMIT 10;

-- 8. Работа поставщиков: объем поставок и уровень цен относительно среднего по тем же товарам
SELECT s.name AS supplier, s.city,
       uniqExact(f.doc_id) AS receipts, sum(f.qty) AS qty, sum(f.amount) AS amount,
       round(avg(f.price / a.avg_price) * 100, 1) AS price_level_pct
FROM dwh.fact_movement AS f FINAL
JOIN (SELECT supplier_id, name, city FROM dwh.dim_supplier FINAL) AS s USING (supplier_id)
JOIN (
    SELECT product_id, avg(price) AS avg_price
    FROM dwh.fact_movement FINAL
    WHERE movement_type = 'receipt'
    GROUP BY product_id
) AS a USING (product_id)
WHERE f.movement_type = 'receipt'
GROUP BY supplier, s.city
ORDER BY amount DESC
LIMIT 10;

-- 9. Текущие остатки по складам и категориям
SELECT w.name AS warehouse, p.category, sum(s.closing_qty) AS qty, countIf(s.closing_qty = 0) AS out_of_stock
FROM mart.stock_daily AS s
JOIN (SELECT warehouse_id, name FROM dwh.dim_warehouse FINAL) AS w USING (warehouse_id)
JOIN (SELECT product_id, category FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
WHERE s.date = (SELECT max(date) FROM mart.stock_daily)
GROUP BY warehouse, p.category
ORDER BY warehouse, qty DESC
LIMIT 12;

-- 10. Исторические остатки: запас на конец каждого квартала по складам
SELECT s.date, w.name AS warehouse, sum(s.closing_qty) AS qty
FROM mart.stock_daily AS s
JOIN (SELECT warehouse_id, name FROM dwh.dim_warehouse FINAL) AS w USING (warehouse_id)
WHERE s.date = toLastDayOfMonth(s.date) AND toMonth(s.date) % 3 = 0
GROUP BY s.date, warehouse
ORDER BY s.date, warehouse;

-- 11. Потенциальный дефицит: запаса хватит меньше чем на 7 дней
SELECT w.name AS warehouse, p.name AS product, s.closing_qty,
       round(s.avg_shipped_30d, 1) AS shipped_per_day, round(s.days_of_cover, 1) AS days_of_cover
FROM mart.stock_daily AS s
JOIN (SELECT warehouse_id, name FROM dwh.dim_warehouse FINAL) AS w USING (warehouse_id)
JOIN (SELECT product_id, name FROM dwh.v_dim_product WHERE is_current) AS p USING (product_id)
WHERE s.date = (SELECT max(date) FROM mart.stock_daily) AND s.days_of_cover < 7
ORDER BY s.days_of_cover
LIMIT 15;

-- 12. Сравнение периодов: выручка по кварталам, 2025 против 2024
SELECT d.quarter,
       sumIf(t.amount_shipped, d.year = 2024) AS revenue_2024,
       sumIf(t.amount_shipped, d.year = 2025) AS revenue_2025,
       round((revenue_2025 / revenue_2024 - 1) * 100, 1) AS growth_pct
FROM mart.turnover_daily AS t
JOIN dwh.dim_date AS d ON d.date = t.date
GROUP BY d.quarter
ORDER BY d.quarter;

-- 13. ABC-анализ: накопленная доля товара в выручке (оконная функция)
SELECT abc, count() AS products, round(sum(revenue)) AS revenue
FROM (
    SELECT product_id, revenue,
           sum(revenue) OVER (ORDER BY revenue DESC, product_id) / sum(revenue) OVER () AS cum_share,
           multiIf(cum_share <= 0.8, 'A', cum_share <= 0.95, 'B', 'C') AS abc
    FROM (SELECT product_id, sum(amount_shipped) AS revenue FROM mart.turnover_daily GROUP BY product_id)
)
GROUP BY abc
ORDER BY abc;

-- 14. Скользящее среднее отгрузок за 7 дней, декабрь 2025 (оконная функция)
SELECT date, shipped,
       round(avg(shipped) OVER (ORDER BY date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW)) AS avg_7d
FROM (SELECT date, sum(qty_shipped) AS shipped FROM mart.turnover_daily GROUP BY date)
ORDER BY date DESC
LIMIT 14
