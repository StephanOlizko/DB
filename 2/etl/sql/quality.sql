-- Проверка 1: каждая строка сама по себе и дубли.
-- Дубль: то же движение (документ, товар, склад, тип, время, количество) под другим id,
-- уже загруженное в факт или встретившееся раньше в этом же батче.
INSERT INTO etl.quarantine
SELECT batch_id, 'stock_movements', source_id,
       multiIf(
           qty IS NULL OR price IS NULL, 'пропущено обязательное значение',
           qty <= 0, 'некорректное количество',
           price <= 0, 'некорректная цена',
           moved_at > extracted_at, 'дата в будущем',
           moved_at < opened_at, 'дата раньше открытия склада',
           NOT doc_found, 'документ не найден',
           movement_type NOT IN ('receipt', 'shipment', 'transfer_in', 'transfer_out'), 'неизвестный тип движения',
           copy_no > 1 OR in_fact, 'дубль',
           '') AS reason,
       formatRowNoNewline('JSONEachRow', source_id, product_id, warehouse_id, movement_type, qty, price, moved_at, doc_type, doc_id),
       now()
FROM (
    SELECT m.*, w.opened_at,
           row_number() OVER (PARTITION BY doc_type, doc_id, product_id, warehouse_id, movement_type, moved_at, qty
                              ORDER BY source_id) AS copy_no,
           (doc_type, doc_id, product_id, warehouse_id, movement_type, moved_at, assumeNotNull(qty)) IN (
               SELECT doc_type, doc_id, product_id, warehouse_id, movement_type, moved_at, qty
               FROM dwh.fact_movement FINAL
               WHERE doc_id IN (SELECT doc_id FROM stg.stock_movements WHERE batch_id = {batch_id:UInt32})
                 AND movement_id NOT IN (SELECT source_id FROM stg.stock_movements WHERE batch_id = {batch_id:UInt32})
           ) AS in_fact
    FROM stg.stock_movements AS m
    LEFT JOIN (SELECT warehouse_id, opened_at FROM dwh.dim_warehouse FINAL) AS w ON w.warehouse_id = m.warehouse_id
    WHERE m.batch_id = {batch_id:UInt32}
)
WHERE reason != '';

-- Проверка 2: отгрузка или перемещение больше остатка.
-- Остаток = уже загруженные факты + движения батча по порядку времени.
-- Первый проход помечает расходы, после которых остаток уходит в минус.
-- Второй проход считает остаток без помеченных строк: отклоняется только тот расход,
-- который сам больше остатка, а не все движения после него.
INSERT INTO etl.quarantine
WITH
batch AS (
    SELECT *, if(movement_type IN ('receipt', 'transfer_in'), qty, -qty) AS delta
    FROM stg.stock_movements
    WHERE batch_id = {batch_id:UInt32}
      AND source_id NOT IN (SELECT source_id FROM etl.quarantine
                            WHERE batch_id = {batch_id:UInt32} AND source_table = 'stock_movements')
),
loaded AS (
    SELECT warehouse_id, product_id, sum(qty_signed) AS balance
    FROM dwh.fact_movement FINAL
    WHERE movement_id NOT IN (SELECT source_id FROM batch)
    GROUP BY warehouse_id, product_id
),
pass1 AS (
    SELECT b.*, l.balance AS start_balance,
           b.delta < 0 AND l.balance + sum(b.delta) OVER w < 0 AS suspect
    FROM batch AS b
    LEFT JOIN loaded AS l ON l.warehouse_id = b.warehouse_id AND l.product_id = b.product_id
    WINDOW w AS (PARTITION BY b.warehouse_id, b.product_id ORDER BY b.moved_at, b.source_id)
),
pass2 AS (
    SELECT *, start_balance + sum(if(suspect, 0, delta)) OVER w AS balance_before
    FROM pass1
    WINDOW w AS (PARTITION BY warehouse_id, product_id ORDER BY moved_at, source_id)
)
SELECT batch_id, 'stock_movements', source_id,
       concat('расход больше остатка (остаток ', toString(balance_before), ')'),
       formatRowNoNewline('JSONEachRow', source_id, product_id, warehouse_id, movement_type, qty, price, moved_at, doc_type, doc_id),
       now()
FROM pass2
WHERE suspect AND qty > balance_before
