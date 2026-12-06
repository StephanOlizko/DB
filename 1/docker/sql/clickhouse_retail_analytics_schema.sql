-- Учебная многотабличная база данных для ClickHouse
-- Предметная область: розничная торговля / e-commerce аналитика
-- Схема ориентирована на аналитические запросы, характерные для ClickHouse.

CREATE DATABASE IF NOT EXISTS retail_analytics;

USE retail_analytics;

DROP TABLE IF EXISTS fact_order_items;
DROP TABLE IF EXISTS fact_orders;
DROP TABLE IF EXISTS fact_inventory_snapshots;
DROP TABLE IF EXISTS dim_products;
DROP TABLE IF EXISTS dim_customers;
DROP TABLE IF EXISTS dim_stores;

CREATE TABLE dim_products
(
    product_id UInt32,
    sku String,
    product_name String,
    category LowCardinality(String),
    subcategory LowCardinality(String),
    brand LowCardinality(String),
    supplier LowCardinality(String),
    unit_price Decimal(12, 2),
    cost_price Decimal(12, 2),
    weight_grams UInt32,
    created_date Date,
    is_active UInt8
)
ENGINE = MergeTree
ORDER BY product_id;

CREATE TABLE dim_customers
(
    customer_id UInt32,
    customer_name String,
    gender LowCardinality(String),
    birth_date Date,
    country LowCardinality(String),
    city LowCardinality(String),
    segment LowCardinality(String),
    registration_date Date,
    email_opt_in UInt8,
    loyalty_level LowCardinality(String)
)
ENGINE = MergeTree
ORDER BY customer_id;

CREATE TABLE dim_stores
(
    store_id UInt16,
    store_name String,
    store_type LowCardinality(String),
    country LowCardinality(String),
    region LowCardinality(String),
    city LowCardinality(String),
    opened_date Date,
    area_sq_m UInt16,
    manager_name String,
    is_active UInt8
)
ENGINE = MergeTree
ORDER BY store_id;

CREATE TABLE fact_orders
(
    order_date Date,
    order_ts DateTime,
    order_id UInt64,
    customer_id UInt32,
    store_id UInt16,
    sales_channel LowCardinality(String),
    payment_type LowCardinality(String),
    order_status LowCardinality(String),
    currency FixedString(3),
    gross_amount Decimal(14, 2),
    discount_amount Decimal(14, 2),
    net_amount Decimal(14, 2),
    delivery_fee Decimal(12, 2)
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(order_date)
ORDER BY (order_date, store_id, customer_id, order_id);

CREATE TABLE fact_order_items
(
    order_date Date,
    order_id UInt64,
    line_no UInt8,
    product_id UInt32,
    quantity UInt16,
    unit_price Decimal(12, 2),
    discount_percent Decimal(5, 2),
    line_gross_amount Decimal(14, 2),
    line_discount_amount Decimal(14, 2),
    line_net_amount Decimal(14, 2)
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(order_date)
ORDER BY (order_date, order_id, line_no, product_id);

CREATE TABLE fact_inventory_snapshots
(
    snapshot_date Date,
    store_id UInt16,
    product_id UInt32,
    stock_on_hand Int32,
    stock_reserved Int32,
    reorder_point Int32,
    inventory_value Decimal(16, 2)
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(snapshot_date)
ORDER BY (snapshot_date, store_id, product_id);
