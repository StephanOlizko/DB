-- Товары с ошибками уходят в карантин
INSERT INTO etl.quarantine
SELECT batch_id, 'products', source_id,
       multiIf(name = '', 'пустое название', price <= 0, 'некорректная цена', '') AS reason,
       formatRowNoNewline('JSONEachRow', source_id, sku, name, category, price),
       now()
FROM stg.products
WHERE batch_id = {batch_id:UInt32} AND reason != '';

-- SCD2: новая версия товара дописывается, только если изменились
-- название, категория или цена. Первая версия действует с начала времен.
INSERT INTO dwh.dim_product
SELECT s.source_id * 1000 + d.versions + 1,
       s.source_id, s.sku, s.name, s.category, s.price,
       if(d.versions = 0, toDateTime64('1970-01-01 00:00:00', 6), s.source_modified_at)
FROM stg.products AS s
LEFT JOIN (
    SELECT product_id,
           count() AS versions,
           argMax((name, toString(category), price), valid_from) AS last
    FROM dwh.dim_product
    GROUP BY product_id
) AS d ON d.product_id = s.source_id
WHERE s.batch_id = {batch_id:UInt32}
  AND s.name != '' AND s.price > 0
  AND (d.versions = 0 OR (s.name, s.category, s.price) != d.last);

-- SCD1: новая строка заменяет старую по ключу
INSERT INTO dwh.dim_supplier
SELECT source_id, name, city, source_modified_at
FROM stg.suppliers
WHERE batch_id = {batch_id:UInt32};

INSERT INTO dwh.dim_warehouse
SELECT source_id, name, city, opened_at, source_modified_at
FROM stg.warehouses
WHERE batch_id = {batch_id:UInt32}
