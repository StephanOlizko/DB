-- Служебные таблицы ETL.

CREATE DATABASE etl;

-- Журнал запусков. Строка батча пишется дважды (running, затем итог),
-- остается последняя. watermark: до какого modified_at источник уже прочитан.
CREATE TABLE etl.batch_log (
    batch_id      UInt32,
    started_at    DateTime,
    finished_at   Nullable(DateTime),
    status        LowCardinality(String),
    rows_read     UInt64,
    rows_loaded   UInt64,
    rows_rejected UInt64,
    error_message String,
    watermark     DateTime64(6),
    logged_at     DateTime64(6) DEFAULT now64(6)
) ENGINE = ReplacingMergeTree(logged_at) ORDER BY batch_id;

-- Карантин: строки, не прошедшие контроль качества.
-- Одна запись на строку источника, повторная проверка ее обновляет.
CREATE TABLE etl.quarantine (
    batch_id     UInt32,
    source_table LowCardinality(String),
    source_id    UInt64,
    reason       LowCardinality(String),
    row_data     String,
    rejected_at  DateTime
) ENGINE = ReplacingMergeTree(rejected_at) ORDER BY (source_table, source_id)
