-- Справочники

CREATE TABLE categories (
    id          serial PRIMARY KEY,
    name        text NOT NULL UNIQUE,
    created_at  timestamp NOT NULL DEFAULT now(),
    modified_at timestamp NOT NULL DEFAULT now()
);

CREATE TABLE products (
    id          serial PRIMARY KEY,
    sku         text NOT NULL UNIQUE,
    name        text NOT NULL,
    category_id int NOT NULL REFERENCES categories,
    price       numeric(12, 2) NOT NULL,
    created_at  timestamp NOT NULL DEFAULT now(),
    modified_at timestamp NOT NULL DEFAULT now()
);

CREATE TABLE suppliers (
    id          serial PRIMARY KEY,
    name        text NOT NULL,
    city        text NOT NULL,
    created_at  timestamp NOT NULL DEFAULT now(),
    modified_at timestamp NOT NULL DEFAULT now()
);

CREATE TABLE warehouses (
    id          serial PRIMARY KEY,
    name        text NOT NULL,
    city        text NOT NULL,
    opened_at   date NOT NULL,
    created_at  timestamp NOT NULL DEFAULT now(),
    modified_at timestamp NOT NULL DEFAULT now()
);

-- Документы

CREATE TABLE receipts (
    id           bigserial PRIMARY KEY,
    supplier_id  int NOT NULL REFERENCES suppliers,
    warehouse_id int NOT NULL REFERENCES warehouses,
    received_at  timestamp NOT NULL,
    created_at   timestamp NOT NULL DEFAULT now(),
    modified_at  timestamp NOT NULL DEFAULT now()
);

CREATE TABLE receipt_items (
    id         bigserial PRIMARY KEY,
    receipt_id bigint NOT NULL REFERENCES receipts,
    product_id int NOT NULL REFERENCES products,
    qty        int NOT NULL,
    price      numeric(12, 2) NOT NULL
);

CREATE TABLE shipments (
    id           bigserial PRIMARY KEY,
    warehouse_id int NOT NULL REFERENCES warehouses,
    customer     text NOT NULL,
    shipped_at   timestamp NOT NULL,
    created_at   timestamp NOT NULL DEFAULT now(),
    modified_at  timestamp NOT NULL DEFAULT now()
);

CREATE TABLE shipment_items (
    id          bigserial PRIMARY KEY,
    shipment_id bigint NOT NULL REFERENCES shipments,
    product_id  int NOT NULL REFERENCES products,
    qty         int NOT NULL,
    price       numeric(12, 2) NOT NULL
);

CREATE TABLE transfers (
    id                bigserial PRIMARY KEY,
    from_warehouse_id int NOT NULL REFERENCES warehouses,
    to_warehouse_id   int NOT NULL REFERENCES warehouses,
    product_id        int NOT NULL REFERENCES products,
    qty               int NOT NULL,
    transferred_at    timestamp NOT NULL,
    created_at        timestamp NOT NULL DEFAULT now(),
    modified_at       timestamp NOT NULL DEFAULT now()
);

-- Журнал движений. Документ задан парой (doc_type, doc_id) без FK,
-- qty и price без проверок: контроль качества выполняет ETL.

CREATE TABLE stock_movements (
    id            bigserial PRIMARY KEY,
    product_id    int NOT NULL REFERENCES products,
    warehouse_id  int NOT NULL REFERENCES warehouses,
    movement_type text NOT NULL,   -- receipt, shipment, transfer_in, transfer_out
    qty           int,
    price         numeric(12, 2),
    moved_at      timestamp NOT NULL,
    doc_type      text NOT NULL,   -- receipt, shipment, transfer
    doc_id        bigint NOT NULL,
    created_at    timestamp NOT NULL DEFAULT now(),
    modified_at   timestamp NOT NULL DEFAULT now()
);

-- Текущие остатки

CREATE TABLE stock (
    warehouse_id int NOT NULL REFERENCES warehouses,
    product_id   int NOT NULL REFERENCES products,
    qty          int NOT NULL,
    modified_at  timestamp NOT NULL DEFAULT now(),
    PRIMARY KEY (warehouse_id, product_id)
);

CREATE INDEX ON stock_movements (modified_at);
CREATE INDEX ON stock_movements (moved_at);
CREATE INDEX ON stock_movements (product_id);
CREATE INDEX ON receipts (modified_at);

-- modified_at обновляется при любом изменении строки

CREATE FUNCTION set_modified_at() RETURNS trigger AS $$
BEGIN
    NEW.modified_at = now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DO $$
DECLARE t text;
BEGIN
    FOR t IN SELECT table_name FROM information_schema.columns
             WHERE table_schema = 'public' AND column_name = 'modified_at'
    LOOP
        EXECUTE format('CREATE TRIGGER trg_modified_at BEFORE UPDATE ON %I
                        FOR EACH ROW EXECUTE FUNCTION set_modified_at()', t);
    END LOOP;
END $$;
