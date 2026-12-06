-- Staging: сырые копии строк источника по батчам.
-- Хранятся 30 дней для разбора инцидентов, затем удаляются по TTL.

CREATE DATABASE stg;

CREATE TABLE stg.products (
    source_id          UInt32,
    sku                String,
    name               String,
    category           String,
    price              Decimal(12, 2),
    source_modified_at DateTime64(6),
    batch_id           UInt32,
    extracted_at       DateTime
) ENGINE = MergeTree ORDER BY (batch_id, source_id)
TTL extracted_at + INTERVAL 30 DAY;

CREATE TABLE stg.suppliers (
    source_id          UInt32,
    name               String,
    city               String,
    source_modified_at DateTime64(6),
    batch_id           UInt32,
    extracted_at       DateTime
) ENGINE = MergeTree ORDER BY (batch_id, source_id)
TTL extracted_at + INTERVAL 30 DAY;

CREATE TABLE stg.warehouses (
    source_id          UInt32,
    name               String,
    city               String,
    opened_at          Date,
    source_modified_at DateTime64(6),
    batch_id           UInt32,
    extracted_at       DateTime
) ENGINE = MergeTree ORDER BY (batch_id, source_id)
TTL extracted_at + INTERVAL 30 DAY;

CREATE TABLE stg.stock_movements (
    source_id          UInt64,
    product_id         UInt32,
    warehouse_id       UInt32,
    movement_type      String,
    qty                Nullable(Int32),
    price              Nullable(Decimal(12, 2)),
    moved_at           DateTime,
    doc_type           String,
    doc_id             UInt64,
    supplier_id        Nullable(UInt32),
    doc_found          Bool,
    source_created_at  DateTime64(6),
    source_modified_at DateTime64(6),
    batch_id           UInt32,
    extracted_at       DateTime
) ENGINE = MergeTree ORDER BY (batch_id, source_id)
TTL extracted_at + INTERVAL 30 DAY
