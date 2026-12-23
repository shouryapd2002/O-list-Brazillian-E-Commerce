/* =====================================================================
   01_staging_clean.sql   (Silver layer, PostgreSQL)
   Input : raw_* tables loaded by notebooks/02_load_raw_to_postgres.ipynb
           (every column is TEXT, exactly as in the CSVs)
   Output: stg_* tables, typed, cleaned, de-duplicated, with primary keys
   Every rule here comes from the data quality audit in notebook 01.
   Safe to re-run: each table is dropped and rebuilt.
   Run while connected to olist_db.
   ===================================================================== */

-- ---------------------------------------------------------------------
-- 1. Customers   (rule: trim + standardise city/state text)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_customers;
CREATE TABLE stg_customers (
    customer_id          CHAR(32)     PRIMARY KEY,   -- one per ORDER
    customer_unique_id   CHAR(32)     NOT NULL,      -- the real person
    zip_code_prefix      CHAR(5),
    city                 VARCHAR(60),
    state                CHAR(2)
);
INSERT INTO stg_customers
SELECT  TRIM(customer_id),
        TRIM(customer_unique_id),
        LPAD(TRIM(customer_zip_code_prefix), 5, '0'),
        LOWER(TRIM(customer_city)),
        UPPER(TRIM(customer_state))
FROM raw_customers;
CREATE INDEX ix_stg_cust_unique ON stg_customers (customer_unique_id);

-- ---------------------------------------------------------------------
-- 2. Sellers
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_sellers;
CREATE TABLE stg_sellers (
    seller_id        CHAR(32)    PRIMARY KEY,
    zip_code_prefix  CHAR(5),
    city             VARCHAR(60),
    state            CHAR(2)
);
INSERT INTO stg_sellers
SELECT  TRIM(seller_id),
        LPAD(TRIM(seller_zip_code_prefix), 5, '0'),
        LOWER(TRIM(seller_city)),
        UPPER(TRIM(seller_state))
FROM raw_sellers;

-- ---------------------------------------------------------------------
-- 3. Products   (rules: fix misspelt columns, translate categories,
--                fill the 2 untranslated + 610 missing categories,
--                0 g weight is impossible -> NULL)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_products;
CREATE TABLE stg_products (
    product_id                  CHAR(32)     PRIMARY KEY,
    category_pt                 VARCHAR(60),
    category                    VARCHAR(60)  NOT NULL,
    product_name_length         INT,
    product_description_length  INT,
    product_photos_qty          INT,
    weight_g                    INT,
    length_cm                   INT,
    height_cm                   INT,
    width_cm                    INT
);
INSERT INTO stg_products
SELECT  p.product_id,
        NULLIF(p.product_category_name, ''),
        COALESCE(
            NULLIF(t.product_category_name_english, ''),
            CASE p.product_category_name
                 WHEN 'pc_gamer' THEN 'pc_gamer'
                 WHEN 'portateis_cozinha_e_preparadores_de_alimentos' THEN 'small_kitchen_appliances'
            END,
            'unknown'),
        NULLIF(p.product_name_lenght, '')::NUMERIC::INT,
        NULLIF(p.product_description_lenght, '')::NUMERIC::INT,
        NULLIF(p.product_photos_qty, '')::NUMERIC::INT,
        NULLIF(NULLIF(p.product_weight_g, '')::NUMERIC::INT, 0),     -- 0 g -> NULL
        NULLIF(p.product_length_cm, '')::NUMERIC::INT,
        NULLIF(p.product_height_cm, '')::NUMERIC::INT,
        NULLIF(p.product_width_cm, '')::NUMERIC::INT
FROM raw_products p
LEFT JOIN raw_category_translation t
       ON t.product_category_name = p.product_category_name;

-- ---------------------------------------------------------------------
-- 4. Orders   (rules: empty string -> NULL, text -> TIMESTAMP)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_orders;
CREATE TABLE stg_orders (
    order_id               CHAR(32)    PRIMARY KEY,
    customer_id            CHAR(32)    NOT NULL,
    order_status           VARCHAR(15) NOT NULL,
    purchase_ts            TIMESTAMP   NOT NULL,
    approved_ts            TIMESTAMP,
    delivered_carrier_ts   TIMESTAMP,
    delivered_customer_ts  TIMESTAMP,
    estimated_delivery_dt  DATE
);
INSERT INTO stg_orders
SELECT  order_id,
        customer_id,
        LOWER(TRIM(order_status)),
        order_purchase_timestamp::TIMESTAMP,
        NULLIF(order_approved_at, '')::TIMESTAMP,
        NULLIF(order_delivered_carrier_date, '')::TIMESTAMP,
        NULLIF(order_delivered_customer_date, '')::TIMESTAMP,
        order_estimated_delivery_date::TIMESTAMP::DATE
FROM raw_orders;
CREATE INDEX ix_stg_orders_customer ON stg_orders (customer_id);
CREATE INDEX ix_stg_orders_purchase ON stg_orders (purchase_ts);

-- ---------------------------------------------------------------------
-- 5. Order items
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_order_items;
CREATE TABLE stg_order_items (
    order_id             CHAR(32)      NOT NULL,
    order_item_id        INT           NOT NULL,
    product_id           CHAR(32)      NOT NULL,
    seller_id            CHAR(32)      NOT NULL,
    shipping_limit_ts    TIMESTAMP,
    price                NUMERIC(10,2) NOT NULL,
    freight_value        NUMERIC(10,2) NOT NULL,
    PRIMARY KEY (order_id, order_item_id)
);
INSERT INTO stg_order_items
SELECT  order_id,
        order_item_id::INT,
        product_id,
        seller_id,
        shipping_limit_date::TIMESTAMP,
        price::NUMERIC(10,2),
        freight_value::NUMERIC(10,2)
FROM raw_order_items;
CREATE INDEX ix_stg_items_product ON stg_order_items (product_id);
CREATE INDEX ix_stg_items_seller  ON stg_order_items (seller_id);

-- ---------------------------------------------------------------------
-- 6. Payments   (rule: 0 instalments is impossible -> 1)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_order_payments;
CREATE TABLE stg_order_payments (
    order_id              CHAR(32)      NOT NULL,
    payment_sequential    INT           NOT NULL,
    payment_type          VARCHAR(15)   NOT NULL,
    payment_installments  INT           NOT NULL,
    payment_value         NUMERIC(10,2) NOT NULL,
    PRIMARY KEY (order_id, payment_sequential)
);
INSERT INTO stg_order_payments
SELECT  order_id,
        payment_sequential::INT,
        LOWER(TRIM(payment_type)),
        GREATEST(payment_installments::INT, 1),
        payment_value::NUMERIC(10,2)
FROM raw_order_payments;

-- ---------------------------------------------------------------------
-- 7. Reviews   (rule: keep ONE review per order, the latest answered)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS stg_order_reviews;
CREATE TABLE stg_order_reviews (
    order_id          CHAR(32)  PRIMARY KEY,
    review_id         CHAR(32)  NOT NULL,
    review_score      SMALLINT  NOT NULL,
    has_comment       SMALLINT  NOT NULL,
    review_created_dt DATE,
    review_answer_ts  TIMESTAMP
);
INSERT INTO stg_order_reviews
SELECT order_id, review_id, review_score, has_comment, review_created_dt, review_answer_ts
FROM (
    SELECT  order_id,
            review_id,
            review_score::SMALLINT                                          AS review_score,
            CASE WHEN TRIM(review_comment_message) <> '' THEN 1 ELSE 0 END  AS has_comment,
            review_creation_date::TIMESTAMP::DATE                           AS review_created_dt,
            review_answer_timestamp::TIMESTAMP                              AS review_answer_ts,
            ROW_NUMBER() OVER (PARTITION BY order_id
                               ORDER BY review_answer_timestamp DESC, review_id) AS rn
    FROM raw_order_reviews
) r
WHERE rn = 1;

-- ---------------------------------------------------------------------
-- 8. Quality checks: every row here should match what notebook 01 found
-- ---------------------------------------------------------------------
SELECT 'stg_customers'      AS table_name, COUNT(*) AS row_count FROM stg_customers
UNION ALL SELECT 'stg_sellers',        COUNT(*) FROM stg_sellers
UNION ALL SELECT 'stg_products',       COUNT(*) FROM stg_products
UNION ALL SELECT 'stg_orders',         COUNT(*) FROM stg_orders
UNION ALL SELECT 'stg_order_items',    COUNT(*) FROM stg_order_items
UNION ALL SELECT 'stg_order_payments', COUNT(*) FROM stg_order_payments
UNION ALL SELECT 'stg_order_reviews',  COUNT(*) FROM stg_order_reviews;  -- = number of orders that have a review
