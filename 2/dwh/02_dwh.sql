-- DWH: звезда. Факт движений и измерения.
-- В каждом измерении есть строка с ключом 0 для неизвестных значений.

CREATE DATABASE dwh;

-- Товар с историей (SCD2): версии только дописываются.
-- product_sk = product_id * 1000 + номер версии.
CREATE TABLE dwh.dim_product (
    product_sk UInt64,
    product_id UInt32,
    sku        String,
    name       String,
    category   LowCardinality(String),
    price      Decimal(12, 2),
    valid_from DateTime64(6)
) ENGINE = MergeTree ORDER BY (product_id, valid_from);

INSERT INTO dwh.dim_product VALUES (0, 0, '', 'Неизвестно', 'Неизвестно', 0, '1970-01-01 00:00:00');

CREATE VIEW dwh.v_dim_product AS
SELECT *,
       lead(valid_from) OVER (PARTITION BY product_id ORDER BY valid_from) AS next_from,
       if(next_from = 0, toDateTime64('2100-01-01 00:00:00', 6), next_from) AS valid_to,
       next_from = 0 AS is_current
FROM dwh.dim_product;

-- Поставщик и склад без истории (SCD1): остается последняя версия строки.
CREATE TABLE dwh.dim_supplier (
    supplier_id        UInt32,
    name               String,
    city               LowCardinality(String),
    source_modified_at DateTime64(6)
) ENGINE = ReplacingMergeTree(source_modified_at) ORDER BY supplier_id;

INSERT INTO dwh.dim_supplier VALUES (0, 'Нет поставщика', 'Неизвестно', '1970-01-01 00:00:00');

CREATE TABLE dwh.dim_warehouse (
    warehouse_id       UInt32,
    name               String,
    city               LowCardinality(String),
    opened_at          Date,
    source_modified_at DateTime64(6)
) ENGINE = ReplacingMergeTree(source_modified_at) ORDER BY warehouse_id;

CREATE TABLE dwh.dim_date (
    date        Date,
    year        UInt16,
    quarter     UInt8,
    month       UInt8,
    month_name  LowCardinality(String),
    day_of_week UInt8,
    is_weekend  Bool
) ENGINE = MergeTree ORDER BY date;

INSERT INTO dwh.dim_date
SELECT d, toYear(d), toQuarter(d), toMonth(d),
       ['Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь', 'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'][toMonth(d)],
       toDayOfWeek(d), toDayOfWeek(d) >= 6
FROM (SELECT toDate('2020-01-01') + number AS d FROM numbers(5844));

-- Факт: одна строка на одно движение одного товара.
-- ReplacingMergeTree: повторная загрузка движения заменяет строку, а не дублирует ее.
-- ORDER BY: запросы фильтруют и группируют по складу, товару и времени.
-- PARTITION BY: запросы за период читают только нужные месяцы.
CREATE TABLE dwh.fact_movement (
    movement_id        UInt64,
    moved_at           DateTime,
    date               Date,
    warehouse_id       UInt32,
    product_id         UInt32,
    product_sk         UInt64,
    supplier_id        UInt32,
    movement_type      LowCardinality(String),
    doc_type           LowCardinality(String),
    doc_id             UInt64,
    qty                Int32,
    qty_signed         Int32,
    price              Decimal(12, 2),
    amount             Decimal(18, 2),
    source_modified_at DateTime64(6),
    batch_id           UInt32
) ENGINE = ReplacingMergeTree(source_modified_at)
PARTITION BY toYYYYMM(moved_at)
ORDER BY (warehouse_id, product_id, moved_at, movement_id)
