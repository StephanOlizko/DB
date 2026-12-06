-- Загрузка фактов: все движения батча, кроме попавших в карантин.
-- ASOF JOIN подбирает версию товара, действовавшую в момент записи движения в источник.
-- Товара нет в измерении: product_sk = 0. Движение без поставщика: supplier_id = 0.
INSERT INTO dwh.fact_movement
SELECT m.source_id,
       m.moved_at,
       toDate(m.moved_at),
       m.warehouse_id,
       m.product_id,
       d.product_sk,
       ifNull(m.supplier_id, 0),
       m.movement_type,
       m.doc_type,
       m.doc_id,
       assumeNotNull(m.qty) AS qty,
       if(m.movement_type IN ('receipt', 'transfer_in'), qty, -qty),
       assumeNotNull(m.price) AS price,
       toDecimal64(price, 2) * qty,
       m.source_modified_at,
       m.batch_id
FROM stg.stock_movements AS m
ASOF LEFT JOIN dwh.dim_product AS d
    ON d.product_id = m.product_id AND d.valid_from <= m.source_created_at
WHERE m.batch_id = {batch_id:UInt32}
  AND m.source_id NOT IN (SELECT source_id FROM etl.quarantine
                          WHERE batch_id = {batch_id:UInt32} AND source_table = 'stock_movements')
;

-- Слияние кусков в партициях, куда пришли новые строки: старые версии строк удаляются
-- физически, и FINAL в запросах перестает стоить времени. Нетронутые партиции пропускаются.
OPTIMIZE TABLE dwh.fact_movement FINAL SETTINGS optimize_skip_merged_partitions = 1
