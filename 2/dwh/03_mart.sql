-- Витрины: готовые итоги с зерном день x склад x товар.

CREATE DATABASE mart;

CREATE TABLE mart.turnover_daily (
    date             Date,
    warehouse_id     UInt32,
    product_id       UInt32,
    qty_received     Int64,
    qty_shipped      Int64,
    qty_transfer_in  Int64,
    qty_transfer_out Int64,
    amount_received  Decimal(18, 2),
    amount_shipped   Decimal(18, 2),
    avg_ship_price   Decimal(18, 2),
    operations       UInt32
) ENGINE = MergeTree
PARTITION BY toYYYYMM(date)
ORDER BY (warehouse_id, product_id, date);

-- Строка есть на каждый день, даже если движений не было
CREATE TABLE mart.stock_daily (
    date            Date,
    warehouse_id    UInt32,
    product_id      UInt32,
    qty_change      Int64,
    closing_qty     Int64,
    avg_shipped_30d Float64,
    days_of_cover   Nullable(Float64)
) ENGINE = MergeTree
PARTITION BY toYYYYMM(date)
ORDER BY (warehouse_id, product_id, date)
