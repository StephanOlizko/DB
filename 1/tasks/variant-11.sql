-- Active: 1789814010872@@127.0.0.1@8123@retail_analytics
-- Active: 1789813936800@@127.0.0.1@5432@retail
-- =========================================================
-- Практические задания, вариант 11
--
-- Блоки 1-6 выполняются на PostgreSQL  (база retail)
-- Блоки 7-8 выполняются на ClickHouse  (база retail_analytics)
--
-- После расширения сервера обе базы работают одновременно, но
-- переключать АКТИВНОЕ ПОДКЛЮЧЕНИЕ в расширении всё равно нужно:
-- Ctrl+Alt+C перед блоками 7-8. Иначе ClickHouse-запрос уйдёт в
-- PostgreSQL и вернёт "database retail_analytics does not exist".
--
-- Все запросы проверены на реальных данных.
-- =========================================================


-- ---------------------------------------------------------
-- Блок 1, задание 9                                [PostgreSQL]
-- Составьте запрос, который выводит уникальный список стран
-- из таблицы sales.store без повторений.
-- ---------------------------------------------------------
-- DISTINCT убирает дубликаты по всему списку выбранных столбцов;
-- здесь столбец один, поэтому получается список уникальных стран.
-- ORDER BY не обязателен, но без него порядок строк не гарантирован.
SELECT DISTINCT country
FROM sales.store
ORDER BY country;
-- Результат: 1 строка (Germany) — в учебных данных всего 3 магазина
-- и все немецкие. Запрос корректен, такова выборка.


-- ---------------------------------------------------------
-- Блок 2, задание 1                                [PostgreSQL]
-- Составьте запрос, который выводит из production.product
-- productid, name, listprice и isactive только для активных
-- товаров с ценой не ниже 500. Отсортируйте результат по
-- listprice по убыванию.
-- ---------------------------------------------------------
-- "не ниже 500" — это >=, а не >.
-- isactive уже boolean, поэтому сравнение с true можно опустить,
-- но оставлено явным для читаемости.
SELECT productid, name, listprice, isactive
FROM production.product
WHERE isactive = true
  AND listprice >= 500
ORDER BY listprice DESC;
-- Результат: 0 строк. В учебных данных продуктовый ассортимент,
-- максимальная цена 8.99, так что порог 500 не проходит никто.
-- Чтобы убедиться, что логика запроса рабочая, замените 500 на 5:
--   ... AND listprice >= 5 ...  -> вернёт 4 товара (8.99, 6.49, 5.99, 5.29),
--   все они активные.


-- ---------------------------------------------------------
-- Блок 3, задание 10                               [PostgreSQL]
-- Составьте запрос, который находит товары без подкатегории,
-- используя LEFT JOIN и проверку на NULL в таблице
-- production.productsubcategory.
-- ---------------------------------------------------------
-- Классический "антиджойн": LEFT JOIN сохраняет все строки слева,
-- а строки без пары справа получают NULL во всех столбцах правой
-- таблицы. Фильтр IS NULL по её ключу и оставляет только их.
-- Проверять на NULL нужно именно столбец ПРАВОЙ таблицы.
SELECT p.productid,
       p.name,
       p.productsubcategoryid
FROM production.product AS p
LEFT JOIN production.productsubcategory AS ps
       ON p.productsubcategoryid = ps.productsubcategoryid
WHERE ps.productsubcategoryid IS NULL
ORDER BY p.productid;
-- Результат: 0 строк — у всех 60 товаров подкатегория заполнена.


-- ---------------------------------------------------------
-- Блок 4, задание 14                               [PostgreSQL]
-- Составьте запрос, который группирует заказы по customerid,
-- заменяя NULL на текст 'anonymous' через COALESCE.
-- Выведите customer_group и order_cnt.
-- ---------------------------------------------------------
-- customerid имеет тип bigint, а подставить нужно строку,
-- поэтому перед COALESCE его приводим к тексту.
-- В GROUP BY повторяем выражение целиком: ссылаться на алиас
-- из SELECT в GROUP BY стандарт не разрешает (PostgreSQL
-- допускает, но лучше писать переносимо).
SELECT COALESCE(customerid::text, 'anonymous') AS customer_group,
       count(*) AS order_cnt
FROM sales.salesorderheader
GROUP BY COALESCE(customerid::text, 'anonymous')
ORDER BY order_cnt DESC, customer_group;
-- Результат: 'anonymous' с 12 заказами плюс клиенты по id.


-- ---------------------------------------------------------
-- Блок 5, задание 7                                [PostgreSQL]
-- Составьте запрос, который выводит магазины, в которых были
-- продажи. Используйте EXISTS и цепочку
-- sales.store -> sales.posterminal -> sales.salesorderheader.
-- ---------------------------------------------------------
-- Прямой связи "магазин - заказ" нет: заказ привязан к терминалу,
-- терминал к магазину. Поэтому EXISTS вложены друг в друга.
-- EXISTS останавливается на первом совпадении и не размножает
-- строки, в отличие от JOIN, — поэтому DISTINCT не нужен.
SELECT s.storeid,
       s.storename,
       s.city,
       s.country
FROM sales.store AS s
WHERE EXISTS (
        SELECT 1
        FROM sales.posterminal AS t
        WHERE t.storeid = s.storeid
          AND EXISTS (
                SELECT 1
                FROM sales.salesorderheader AS oh
                WHERE oh.posterminalid = t.posterminalid
          )
)
ORDER BY s.storeid;
-- Результат: 3 магазина — продажи есть во всех.


-- ---------------------------------------------------------
-- Блок 6, задание 4                                [PostgreSQL]
-- Составьте запрос, который нумерует товары внутри каждой
-- подкатегории по убыванию listprice с помощью ROW_NUMBER().
-- Выведите subcategory_name, productid, product_name,
-- listprice и rn.
-- ---------------------------------------------------------
-- PARTITION BY задаёт границы нумерации (внутри подкатегории),
-- ORDER BY внутри OVER — порядок, по которому присваиваются номера.
-- Это независимо от ORDER BY всего запроса.
SELECT ps.name        AS subcategory_name,
       p.productid,
       p.name         AS product_name,
       p.listprice,
       ROW_NUMBER() OVER (PARTITION BY ps.productsubcategoryid
                          ORDER BY p.listprice DESC, p.productid) AS rn
FROM production.product AS p
JOIN production.productsubcategory AS ps
  ON p.productsubcategoryid = ps.productsubcategoryid
ORDER BY subcategory_name, rn;
-- Результат: 60 строк, нумерация рестартует в каждой подкатегории.
--
-- Зачем ", p.productid" в OVER: в подкатегории Yogurt два товара
-- с одинаковой ценой 0.65 (id 26 и 27). Без вторичного ключа
-- ROW_NUMBER() раздаёт им 2 и 3 в порядке, который SQL не
-- гарантирует. С ним номер детерминирован: меньший id идёт первым.


-- =========================================================
-- Дальше ClickHouse: ./db ch и смена подключения (Ctrl+Alt+C)
-- =========================================================


-- ---------------------------------------------------------
-- Блок 7, задание 10                               [ClickHouse]
-- Постройте запрос, который для каждого заказа пытается
-- подобрать ближайший предыдущий снимок остатка по тому же
-- магазину и товару. Необходимо вывести order_id, order_ts,
-- store_id, product_id, snapshot_date, stock_on_hand.
-- Используйте ASOF JOIN.
-- ---------------------------------------------------------
-- Товар живёт не в заказе, а в его позициях, поэтому сначала
-- обычный JOIN с fact_order_items, и только потом ASOF.
--
-- Правила ASOF JOIN (проверены на ClickHouse 25.8):
--   1. Нужно хотя бы одно равенство, иначе ошибка
--      "ASOF join needs at least one equi-join column".
--   2. Неравенство между таблицами ровно одно и только порядковое
--      (<, <=, >, >=); два неравенства или != дают ошибку.
--   3. Место неравенства в ON не важно: в старых версиях его
--      требовали последним, в 25.8 результат одинаковый.
--   4. LEFT даёт NULL, если предыдущего снимка нет; без LEFT
--      такие заказы просто исчезнут из результата.
SELECT oi.order_id      AS order_id,
       o.order_ts       AS order_ts,
       o.store_id       AS store_id,
       oi.product_id    AS product_id,
       inv.snapshot_date AS snapshot_date,
       inv.stock_on_hand AS stock_on_hand
FROM fact_orders AS o
INNER JOIN fact_order_items AS oi
        ON oi.order_id = o.order_id
ASOF LEFT JOIN fact_inventory_snapshots AS inv
        ON inv.store_id   = o.store_id
       AND inv.product_id = oi.product_id
       AND inv.snapshot_date <= o.order_date
ORDER BY order_id, product_id;
-- Результат: 72 997 строк — ровно столько, сколько строк в
-- fact_order_items. Ни одна позиция не потеряна и не задвоена,
-- снимок нашёлся для всех (NULL-ов нет).
--
-- Про "<=" против "<": с "<=" снимок, снятый в день заказа,
-- считается подходящим — таких случаев 2454. Если трактовать
-- "предыдущий" строго, поставьте "<": строк останется столько же
-- и NULL-ов по-прежнему не будет, изменится лишь выбранный снимок
-- для этих 2454 позиций. Вариант с "<=" принят как стандартный
-- для задачи "последнее известное значение на момент времени".
-- Для просмотра добавьте LIMIT 20.


-- ---------------------------------------------------------
-- Блок 8, задание 15                               [ClickHouse]
-- Для каждого клиента определите, является ли текущий заказ
-- максимальным по сумме для этого клиента. Выведите
-- customer_id, order_id, net_amount, max_customer_order,
-- is_max_order. Используйте MAX() OVER (PARTITION BY customer_id)
-- и вычисляемый признак.
-- ---------------------------------------------------------
-- Окно без ORDER BY внутри OVER охватывает всю группу клиента
-- целиком — именно это и нужно для максимума по клиенту.
-- Признак is_max_order возвращается как UInt8 (0/1).
SELECT customer_id,
       order_id,
       net_amount,
       max(net_amount) OVER (PARTITION BY customer_id) AS max_customer_order,
       net_amount = max(net_amount) OVER (PARTITION BY customer_id) AS is_max_order
FROM fact_orders
ORDER BY customer_id, order_id;
-- Результат: 36 338 строк. Проверено: клиентов 3000 и единиц
-- is_max_order тоже ровно 3000, то есть ничьих по максимуму нет
-- и у каждого клиента ровно одна строка с 1.
-- Для просмотра добавьте LIMIT 20.
