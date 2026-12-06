# Модель данных: PostgreSQL и ClickHouse

Две базы описывают одну предметную область — розничную торговлю, — но устроены
принципиально по-разному. Ниже схемы и то, что из них следует для запросов.

Числа в скобках — фактическое количество строк в учебных данных.

---

## PostgreSQL — база `retail`

Нормализованная схема, 10 таблиц в 4 схемах, связи через внешние ключи.

### Товарная иерархия (схема `production`)

```
        ┌──────────────────────────────┐
        │ production.productcategory   │ (5)
        │──────────────────────────────│
        │ PK productcategoryid         │
        │    name              UNIQUE  │
        └──────────────┬───────────────┘
                       │ 1
                       │
                       │ N
        ┌──────────────▼───────────────┐
        │ production.productsubcategory│ (15)
        │──────────────────────────────│
        │ PK productsubcategoryid      │
        │ FK productcategoryid  NOT NULL
        │    name                      │
        └──────────────┬───────────────┘
                       │ 1
                       │
                       │ N
        ┌──────────────▼───────────────┐
        │ production.product           │ (60)
        │──────────────────────────────│
        │ PK productid                 │
        │ FK productsubcategoryid NOT NULL   <-- важно: NOT NULL!
        │    name, productnumber UNIQUE│
        │    listprice, standardcost   │
        │    isactive, sellstartdate   │
        │    sellenddate (nullable)    │
        └──────────────────────────────┘
```

### Цепочка продаж (схема `sales`)

```
 ┌───────────────────┐         ┌──────────────────────┐
 │ person.person     │ (24)    │ sales.store          │ (3)
 │───────────────────│         │──────────────────────│
 │ PK personid       │         │ PK storeid           │
 │    firstname      │         │    storename, city   │
 │    middlename NULL│         │    country, isactive │
 │    lastname       │         └──────────┬───────────┘
 └─────────┬─────────┘                    │ 1
           │ 1                            │
           │                              │ N
           │ 0..1   (personid UNIQUE)     │
 ┌─────────▼─────────┐         ┌──────────▼───────────┐
 │ sales.customer    │ (24)    │ sales.posterminal    │ (6)
 │───────────────────│         │──────────────────────│
 │ PK customerid     │         │ PK posterminalid     │
 │ FK personid  NULL │         │ FK storeid   NOT NULL│
 │    customertype   │         │    terminalcode      │
 │    isactive       │         │    lastservicedat    │
 └─────────┬─────────┘         └──────────┬───────────┘
           │ 1                            │ 1
           │                              │
           │ 0..N                         │ N
           │  customerid NULL =           │  posterminalid
           │  анонимная продажа           │  NOT NULL
           │                              │
           │   ┌──────────────────────────▼──┐
           └──►│ sales.salesorderheader      │ (90)
               │─────────────────────────────│
               │ PK salesorderid             │
               │ FK customerid      NULL     │
               │ FK posterminalid   NOT NULL │
               │    orderdate, status        │
               │    subtotal, taxamt, freight│
               │    totaldue  = GENERATED    │
               └──────────────┬──────────────┘
                              │ 1
                              │
                              │ N   (ON DELETE CASCADE)
               ┌──────────────▼──────────────┐
               │ sales.salesorderdetail      │ (280)
               │─────────────────────────────│
               │ PK salesorderdetailid       │
               │ FK salesorderid    NOT NULL │
               │ FK productid       NOT NULL │──► production.product
               │    orderqty, unitprice      │
               │    unitpricediscount        │
               │    linetotal = GENERATED    │
               └─────────────────────────────┘
```

### Остатки (схема `inventory`)

Связующая таблица между магазином и товаром:

```
  sales.store (3)                production.product (60)
        │                                  │
        │ 1                              1 │
        │            N       N             │
        └───────────►┌──────────────────┐◄─┘
                     │ inventory.       │ (180 = 3 x 60)
                     │   storeinventory │
                     │──────────────────│
                     │ PK storeinventoryid
                     │ FK storeid       │
                     │ FK productid     │
                     │ UNIQUE(storeid, productid)
                     │    quantityonhand│
                     │    reorderpoint  │
                     │    safetystocklevel
                     └──────────────────┘
```

### Что из схемы следует для заданий

**Магазин и заказ напрямую не связаны.** Заказ привязан к терминалу, терминал —
к магазину. Любой вопрос вида «продажи по магазинам» требует цепочки из трёх
таблиц: `store → posterminal → salesorderheader`. Это ровно задание блока 5.

**`customerid` в заказе допускает NULL** — так хранятся анонимные розничные
продажи (12 штук из 90). Отсюда `COALESCE` в задании блока 4 и необходимость
`LEFT JOIN`, если нужны все заказы вместе с анонимными.

**`productsubcategoryid` в товаре объявлен NOT NULL.** Поэтому задание блока 3
(«товары без подкатегории») на этих данных всегда даёт пустой результат — схема
физически запрещает такие строки. Запрос всё равно должен быть написан верно.

**`totaldue` и `linetotal` — вычисляемые столбцы** (`GENERATED ALWAYS AS ...
STORED`). Их нельзя вставлять или изменять напрямую, но читаются они как обычные.

---

## ClickHouse — база `retail_analytics`

Схема «звезда»: таблицы фактов в центре, справочники по краям.
Внешних ключей **нет вообще** — ClickHouse их не поддерживает. Связи существуют
только как договорённость, соблюдать её должен сам запрос.

```
   ┌────────────────────────┐          ┌────────────────────────┐
   │ dim_customers   (3 000)│          │ dim_stores        (24) │
   │────────────────────────│          │────────────────────────│
   │ customer_id            │          │ store_id               │
   │ customer_name          │          │ store_name, store_type │
   │ country, city          │          │ country, region, city  │
   │ segment, loyalty_level │          │ area_sq_m, is_active   │
   │ ORDER BY customer_id   │          │ ORDER BY store_id      │
   └───────────┬────────────┘          └───────────┬────────────┘
               │ customer_id                       │ store_id
               │                                   │
               └─────────────┐       ┌─────────────┘
                             ▼       ▼
               ┌──────────────────────────────────┐
               │ fact_orders              (36 338)│
               │──────────────────────────────────│
               │ order_id, order_date, order_ts   │
               │ customer_id, store_id            │
               │ sales_channel, payment_type      │
               │ gross/discount/net_amount        │
               │                                  │
               │ PARTITION BY toYYYYMM(order_date)│
               │ ORDER BY (order_date, store_id,  │
               │           customer_id, order_id) │
               └────────────────┬─────────────────┘
                                │ order_id
                                │
               ┌────────────────▼─────────────────┐        ┌──────────────────────┐
               │ fact_order_items         (72 997)│        │ dim_products   (120) │
               │──────────────────────────────────│        │──────────────────────│
               │ order_id, line_no                │        │ product_id, sku      │
               │ product_id  ────────────────────────────► │ product_name         │
               │ quantity, unit_price             │        │ category, subcategory│
               │ discount_percent                 │        │ brand, supplier      │
               │ line_gross/discount/net_amount   │        │ unit_price, cost_price
               │                                  │        │ ORDER BY product_id  │
               │ PARTITION BY toYYYYMM(order_date)│        └──────────┬───────────┘
               │ ORDER BY (order_date, order_id,  │                   │
               │           line_no, product_id)   │                   │ product_id
               └──────────────────────────────────┘                   │
                                                                      │
               ┌──────────────────────────────────┐                   │
               │ fact_inventory_snapshots (34 560)│◄──────────────────┘
               │──────────────────────────────────│
               │ snapshot_date                    │
               │ store_id, product_id             │
               │ stock_on_hand, stock_reserved    │
               │ reorder_point, inventory_value   │
               │                                  │
               │ PARTITION BY toYYYYMM(snapshot_date)
               │ ORDER BY (snapshot_date,         │
               │           store_id, product_id)  │
               └──────────────────────────────────┘
```

### Что из схемы следует для заданий

**`product_id` есть только в `fact_order_items`, не в `fact_orders`.** Любой
вопрос «заказ + товар» требует сначала соединить заказ с его позициями. Это
причина, по которой в задании блока 7 два JOIN, а не один.

**`ORDER BY` в объявлении таблицы — это не сортировка, а первичный ключ**
(ключ сортировки MergeTree). Он определяет физический порядок строк на диске и
то, какие фильтры будут быстрыми. Для `ASOF JOIN` это принципиально: он опирается
на упорядоченность по времени.

**`LowCardinality(String)`** у `category`, `brand`, `country` — словарное сжатие
для столбцов с небольшим числом различных значений. На запросы не влияет, пишется
как обычная строка.

**Все суммы — `Decimal`**, не float. Сравнения точные, ошибок округления нет.

---

## Чем эти две модели отличаются по сути

| | PostgreSQL (`retail`) | ClickHouse (`retail_analytics`) |
|---|---|---|
| Назначение | учёт операций (OLTP) | аналитика (OLAP) |
| Форма | нормализованная, 10 таблиц | звезда, 3 факта + 3 справочника |
| Внешние ключи | есть, с CASCADE/RESTRICT | нет как явления |
| Целостность | гарантирует СУБД | ответственность запроса |
| Дубликаты | запрещены ограничениями | возможны, СУБД не проверяет |
| Объём | ~500 строк всего | ~147 тыс. строк |
| Хранение | построчное | поколоночное |
| Ключ | PRIMARY KEY, уникален | ORDER BY, уникальность НЕ гарантирует |
| Типичный запрос | точечная выборка по ключу | агрегат по миллионам строк |

Практический вывод: в PostgreSQL модель защищает вас от бессмысленных данных, а
в ClickHouse — не мешает быстро считать. Поэтому в ClickHouse появляется
`ASOF JOIN` (блок 7), которого в PostgreSQL нет вовсе: он решает типично
аналитическую задачу «найти ближайшее предыдущее значение по времени».
