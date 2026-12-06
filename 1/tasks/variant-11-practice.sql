-- Active: 1789813936800@@127.0.0.1@5432@retail
-- =========================================================
-- Практические задания, вариант 11 — САМОСТОЯТЕЛЬНО
--
-- Пишите свой запрос под каждым заданием, затем ставьте курсор
-- внутрь него и жмите Ctrl+Enter.
--
-- Блоки 1-6 — PostgreSQL (база retail)
-- Блоки 7-8 — ClickHouse (база retail_analytics)
-- Обе базы подняты одновременно, но активное подключение в
-- расширении надо переключать вручную: Ctrl+Alt+C перед блоком 7.
--
-- Под каждым заданием есть строка "Самопроверка" — что должно
-- получиться. Готовые решения лежат в variant-11.sql,
-- подглядывайте только после своей попытки.
-- =========================================================


-- ---------------------------------------------------------
-- Блок 1, задание 9                                [PostgreSQL]
-- Составьте запрос, который выводит уникальный список стран
-- из таблицы sales.store без повторений.
--
-- Самопроверка: 1 строка, Germany.
-- Подсказка: тема блока — DISTINCT.
-- ---------------------------------------------------------
select distinct country from sales.store;
-- [ВЕРНО] 1 строка (Germany), совпадает с эталоном.



-- ---------------------------------------------------------
-- Блок 2, задание 1                                [PostgreSQL]
-- Составьте запрос, который выводит из production.product
-- productid, name, listprice и isactive только для активных
-- товаров с ценой не ниже 500. Отсортируйте результат по
-- listprice по убыванию.
--
-- Самопроверка: 0 строк — в данных максимальная цена 8.99.
-- Это нормально. Чтобы проверить саму логику, временно
-- подставьте порог 5 — должно выйти 4 товара.
-- Подсказка: "не ниже" — это >=, а не >.
-- ---------------------------------------------------------

SELECT pp.productid, pp.name, pp.listprice, pp.isactive
from production.product as pp
    
where pp.isactive = True and pp.listprice >= 500 --500?
ORDER BY pp.listprice DESC;
-- [ВЕРНО] 0 строк — так и должно быть. Да, именно 500: это порог
-- из условия. Максимальная цена в данных 8.99, поэтому пусто.
-- С порогом 5 тот же запрос даёт 4 товара — фильтр рабочий.
-- Добавлена ";" в конце: без неё Ctrl+Enter склеивал бы этот
-- запрос со следующим блоком.

-- ---------------------------------------------------------
-- Блок 3, задание 10                               [PostgreSQL]
-- Составьте запрос, который находит товары без подкатегории,
-- используя LEFT JOIN и проверку на NULL в таблице
-- production.productsubcategory.
--
-- Самопроверка: 0 строк — подкатегория заполнена у всех 60 товаров.
-- Подсказка: IS NULL проверяется по столбцу ПРАВОЙ таблицы,
-- а не по внешнему ключу в левой.
-- ---------------------------------------------------------

Select pp.productid, pp.name
from production.product as pp
left join  production.productsubcategory as ps on pp.productsubcategoryid = ps.productsubcategoryid
where ps.productsubcategoryid is NULL;
-- [ВЕРНО] 0 строк. IS NULL стоит на столбце правой таблицы —
-- именно так и работает антиджойн.


-- ---------------------------------------------------------
-- Блок 4, задание 14                               [PostgreSQL]
-- Составьте запрос, который группирует заказы по customerid,
-- заменяя NULL на текст 'anonymous' через COALESCE.
-- Выведите customer_group и order_cnt.
--
-- Самопроверка: строка 'anonymous' с 12 заказами и дальше
-- клиенты по id (у самых активных по 4 заказа).
-- Подсказка: customerid — bigint, а подставить надо строку.
-- ---------------------------------------------------------

Select coalesce(ss.customerid::text, 'anonymous') as customer_group, count(*) as order_cnt
From  sales.salesorderheader as ss
group by coalesce(ss.customerid::text, 'anonymous');
-- [ВЕРНО] anonymous = 12, расхождений с эталоном 0.
-- Добавлены алиасы customer_group и order_cnt: без них колонки
-- назывались "coalesce" и "count", а задание требует именно эти имена.


-- ---------------------------------------------------------
-- Блок 5, задание 7                                [PostgreSQL]
-- Составьте запрос, который выводит магазины, в которых были
-- продажи. Используйте EXISTS и цепочку
-- sales.store -> sales.posterminal -> sales.salesorderheader.
--
-- Самопроверка: 3 магазина (Aachen, Cologne, Dusseldorf).
-- Подсказка: прямой связи магазин-заказ нет, заказ привязан
-- к терминалу. EXISTS придётся вложить друг в друга.
-- ---------------------------------------------------------

Select ss.storeid, ss.storename
from sales.store as ss
where EXISTS(select * from sales.posterminal as sp
             where sp.storeid=ss.storeid
               and EXISTS(select * from sales.salesorderheader as soh
                          where soh.posterminalid=sp.posterminalid));
-- [ВЕРНО] 3 магазина, два вложенных EXISTS по нужной цепочке.
-- "select *" внутри EXISTS работает так же, как "select 1" —
-- EXISTS проверяет только факт наличия строк.


-- ---------------------------------------------------------
-- Блок 6, задание 4                                [PostgreSQL]
-- Составьте запрос, который нумерует товары внутри каждой
-- подкатегории по убыванию listprice с помощью ROW_NUMBER().
-- Выведите subcategory_name, productid, product_name,
-- listprice и rn.
--
-- Самопроверка: 60 строк; в каждой подкатегории нумерация
-- начинается заново с 1 (первая — Bread, Wholegrain Bread, 1.69).
-- Подсказка: ORDER BY внутри OVER и ORDER BY всего запроса —
-- это два разных ORDER BY.
-- ---------------------------------------------------------

Select pps.name as subcategory_name, pp.productid, pp.name as product_name, pp.listprice,
       ROW_NUMBER() OVER (PARTITION BY pps.productsubcategoryid ORDER BY pp.listprice desc, pp.productid) as rn
FROM production.productsubcategory as pps
JOIN production.product as pp on pps.productsubcategoryid = pp.productsubcategoryid
ORDER BY subcategory_name, rn;
-- [ВЕРНО] 60 строк, расхождений с эталоном 0.
-- Добавлен вторичный ключ ", pp.productid" в OVER: в подкатегории
-- Yogurt два товара с одинаковой ценой 0.65 — Peach (id 26) и
-- Strawberry (id 27). Без второго ключа ROW_NUMBER() раздаёт им
-- 2 и 3 в порядке, который SQL не гарантирует; теперь меньший id
-- всегда получает меньший номер.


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
--
-- Самопроверка: первая строка — order_id 1000001, store_id 14,
-- product_id 1003, snapshot_date 2025-01-01, stock_on_hand 13.
-- Добавьте LIMIT 20, иначе вернётся 72 997 строк.
-- Подсказка: product_id есть только в fact_order_items, так что
-- сначала обычный JOIN. В ASOF нужно хотя бы одно равенство и
-- ровно одно неравенство (<, <=, >, >=).
-- ---------------------------------------------------------

Select foi.order_id as order_id, fo.order_ts, fo.store_id as store_id, foi.product_id as product_id,
       fis.snapshot_date, fis.stock_on_hand
from fact_orders as fo
join fact_order_items as foi on foi.order_id = fo.order_id
asof left join fact_inventory_snapshots as fis on fis.store_id = fo.store_id
                                              and fis.product_id = foi.product_id
                                              and fis.snapshot_date <= fo.order_date
order by order_id, product_id;
-- [ВЕРНО] 72 997 строк = ровно столько позиций в fact_order_items:
-- ничего не потеряно и не задвоено. Первая строка совпадает с
-- самопроверкой (1000001, 14, 1003, 2025-01-01, 13).
-- Алиасы у order_id, store_id и product_id обязательны: эти имена
-- есть в двух таблицах сразу, и без алиаса ClickHouse называет
-- колонку "foi.order_id", "fo.store_id" и т.д.
-- Для просмотра в расширении временно допишите limit 20.


-- ---------------------------------------------------------
-- Блок 8, задание 15                               [ClickHouse]
-- Для каждого клиента определите, является ли текущий заказ
-- максимальным по сумме для этого клиента. Выведите
-- customer_id, order_id, net_amount, max_customer_order,
-- is_max_order. Используйте MAX() OVER (PARTITION BY customer_id)
-- и вычисляемый признак.
--
-- Самопроверка: у клиента 1 максимум 5161.47, и у всех его
-- заказов кроме одного is_max_order = 0. Ничьих по максимуму
-- в данных нет: 3000 клиентов и ровно 3000 единиц.
-- Добавьте LIMIT 20, иначе вернётся 36 338 строк.
-- Подсказка: окну не нужен ORDER BY внутри OVER — максимум
-- считается по всей группе клиента.
-- ---------------------------------------------------------

Select fo.customer_id, fo.order_id, fo.net_amount,
       max(fo.net_amount) OVER (PARTITION BY fo.customer_id) as max_customer_order,
       fo.net_amount = max(fo.net_amount) OVER (PARTITION BY fo.customer_id) as is_max_order
from fact_orders as fo
order by fo.customer_id, fo.order_id;
-- [ВЕРНО] 36 338 строк. У клиента 1 тринадцать заказов, максимум
-- 5161.47 у заказа 1015450 — только у него is_max_order = 1.
-- По всей таблице 3000 клиентов и ровно 3000 единиц: ничьих нет.
-- Для просмотра в расширении временно допишите limit 20.
