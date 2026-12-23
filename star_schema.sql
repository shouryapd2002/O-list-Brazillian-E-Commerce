/* =====================================================================
   02_star_schema.sql   (Gold layer, PostgreSQL)
   Input : stg_* tables from 01_staging_clean.sql
   Output: a star schema that Power BI imports directly

        dim_date ─┐
     dim_customer ─┼── fact_orders        (1 row per order)
                   ├── fact_order_items   (1 row per item line)  ── dim_product, dim_seller
                   └── fact_payments      (1 row per payment)
   ref_state_region links customer/seller states to full names + regions.
   Run while connected to olist_db. Safe to re-run.
   ===================================================================== */

-- Drop in dependency order (views first, they read these tables)
DROP VIEW  IF EXISTS vw_seller_scorecard, vw_customer_rfm, vw_cohort_retention;
DROP TABLE IF EXISTS fact_order_items, fact_payments, fact_orders,
                     dim_customer, dim_seller, dim_product, dim_date, ref_state_region;

-- ---------------------------------------------------------------------
-- 0. Reference: Brazilian states -> name and macro-region
-- ---------------------------------------------------------------------
CREATE TABLE ref_state_region (
    state       CHAR(2)      PRIMARY KEY,
    state_name  VARCHAR(40)  NOT NULL,
    region      VARCHAR(15)  NOT NULL
);
INSERT INTO ref_state_region VALUES
('AC','Acre','North'),('AP','Amapa','North'),('AM','Amazonas','North'),('PA','Para','North'),
('RO','Rondonia','North'),('RR','Roraima','North'),('TO','Tocantins','North'),
('AL','Alagoas','Northeast'),('BA','Bahia','Northeast'),('CE','Ceara','Northeast'),
('MA','Maranhao','Northeast'),('PB','Paraiba','Northeast'),('PE','Pernambuco','Northeast'),
('PI','Piaui','Northeast'),('RN','Rio Grande do Norte','Northeast'),('SE','Sergipe','Northeast'),
('DF','Distrito Federal','Center-West'),('GO','Goias','Center-West'),
('MT','Mato Grosso','Center-West'),('MS','Mato Grosso do Sul','Center-West'),
('ES','Espirito Santo','Southeast'),('MG','Minas Gerais','Southeast'),
('RJ','Rio de Janeiro','Southeast'),('SP','Sao Paulo','Southeast'),
('PR','Parana','South'),('RS','Rio Grande do Sul','South'),('SC','Santa Catarina','South');

-- ---------------------------------------------------------------------
-- 1. dim_date  (one row per day, generated with generate_series)
-- ---------------------------------------------------------------------
CREATE TABLE dim_date (
    date_key       INT         PRIMARY KEY,   -- 20170131
    full_date      DATE        NOT NULL,
    year           SMALLINT    NOT NULL,
    quarter        VARCHAR(2)  NOT NULL,
    month_num      SMALLINT    NOT NULL,
    month_name     VARCHAR(10) NOT NULL,
    month_start    DATE        NOT NULL,      -- use this on chart axes
    month_label    CHAR(7)     NOT NULL,      -- 2017-01
    weekday_num    SMALLINT    NOT NULL,      -- 1 = Monday
    weekday_name   VARCHAR(10) NOT NULL,
    is_weekend     SMALLINT    NOT NULL
);
INSERT INTO dim_date
SELECT  TO_CHAR(dt, 'YYYYMMDD')::INT,
        dt,
        EXTRACT(YEAR FROM dt),
        'Q' || EXTRACT(QUARTER FROM dt),
        EXTRACT(MONTH FROM dt),
        TO_CHAR(dt, 'FMMonth'),
        DATE_TRUNC('month', dt)::DATE,
        TO_CHAR(dt, 'YYYY-MM'),
        EXTRACT(ISODOW FROM dt),
        TO_CHAR(dt, 'FMDay'),
        CASE WHEN EXTRACT(ISODOW FROM dt) >= 6 THEN 1 ELSE 0 END
FROM generate_series(DATE '2016-09-01', DATE '2018-12-31', INTERVAL '1 day') AS g(d),
     LATERAL (SELECT d::DATE AS dt) x;

-- ---------------------------------------------------------------------
-- 2. fact_orders  (order grain: every order KPI lives here)
-- ---------------------------------------------------------------------
CREATE TABLE fact_orders (
    order_id                 CHAR(32)      PRIMARY KEY,
    customer_unique_id       CHAR(32)      NOT NULL,
    purchase_date_key        INT           NOT NULL,
    order_status             VARCHAR(15)   NOT NULL,
    is_valid_sale            SMALLINT      NOT NULL,  -- 0 for canceled / unavailable
    in_analysis_window       SMALLINT      NOT NULL,  -- 1 for Jan 2017 - Aug 2018
    purchase_ts              TIMESTAMP     NOT NULL,
    purchase_hour            SMALLINT      NOT NULL,  -- 0-23, for the weekday x hour heatmap
    delivered_customer_ts    TIMESTAMP,
    estimated_delivery_dt    DATE,
    items_count              INT           NOT NULL,
    sellers_count            INT           NOT NULL,
    item_value               NUMERIC(12,2) NOT NULL,  -- GMV: product revenue
    freight_value            NUMERIC(12,2) NOT NULL,
    order_value              NUMERIC(12,2) NOT NULL,  -- item + freight
    payment_value            NUMERIC(12,2) NOT NULL,
    main_payment_type        VARCHAR(15),
    max_installments         INT,
    approval_hours           NUMERIC(8,2),
    seller_to_carrier_days   NUMERIC(8,2),            -- NULL if timestamps are impossible
    carrier_to_customer_days NUMERIC(8,2),
    delivery_days            NUMERIC(8,2),            -- purchase -> customer
    promised_days            INT,                     -- purchase -> estimated date
    delay_days               INT,                     -- >0 means late
    delivery_status          VARCHAR(15)   NOT NULL,  -- On time / Late / Not delivered
    delay_bucket             VARCHAR(20)   NOT NULL,  -- sorted labels for charts
    order_value_band         VARCHAR(15)   NOT NULL,
    review_score             SMALLINT,
    customer_order_number    INT,                     -- 1 = first valid order of that person
    is_repeat_order          SMALLINT      NOT NULL
);

INSERT INTO fact_orders
SELECT
    o.order_id,
    c.customer_unique_id,
    TO_CHAR(o.purchase_ts, 'YYYYMMDD')::INT,
    o.order_status,
    CASE WHEN o.order_status IN ('canceled', 'unavailable') THEN 0 ELSE 1 END,
    CASE WHEN o.purchase_ts >= '2017-01-01' AND o.purchase_ts < '2018-09-01' THEN 1 ELSE 0 END,
    o.purchase_ts,
    EXTRACT(HOUR FROM o.purchase_ts),
    o.delivered_customer_ts,
    o.estimated_delivery_dt,
    COALESCE(i.items_count, 0),
    COALESCE(i.sellers_count, 0),
    COALESCE(i.item_value, 0),
    COALESCE(i.freight_value, 0),
    COALESCE(i.item_value, 0) + COALESCE(i.freight_value, 0),
    COALESCE(p.payment_value, 0),
    pm.payment_type,
    p.max_installments,
    ROUND(EXTRACT(EPOCH FROM (o.approved_ts - o.purchase_ts)) / 3600, 2),
    CASE WHEN o.delivered_carrier_ts >= o.purchase_ts
         THEN ROUND(EXTRACT(EPOCH FROM (o.delivered_carrier_ts - o.purchase_ts)) / 86400, 2) END,
    CASE WHEN o.delivered_customer_ts >= o.delivered_carrier_ts
         THEN ROUND(EXTRACT(EPOCH FROM (o.delivered_customer_ts - o.delivered_carrier_ts)) / 86400, 2) END,
    ROUND(EXTRACT(EPOCH FROM (o.delivered_customer_ts - o.purchase_ts)) / 86400, 2),
    o.estimated_delivery_dt - o.purchase_ts::DATE,
    o.delivered_customer_ts::DATE - o.estimated_delivery_dt,
    CASE WHEN o.delivered_customer_ts IS NULL THEN 'Not delivered'
         WHEN o.delivered_customer_ts::DATE > o.estimated_delivery_dt THEN 'Late'
         ELSE 'On time' END,
    CASE WHEN o.delivered_customer_ts IS NULL THEN '0. Not delivered'
         WHEN o.delivered_customer_ts::DATE - o.estimated_delivery_dt <= -10 THEN '1. 10+ days early'
         WHEN o.delivered_customer_ts::DATE - o.estimated_delivery_dt <= -5  THEN '2. 5-9 days early'
         WHEN o.delivered_customer_ts::DATE - o.estimated_delivery_dt <= 0   THEN '3. 0-4 days early'
         WHEN o.delivered_customer_ts::DATE - o.estimated_delivery_dt <= 3   THEN '4. 1-3 days late'
         WHEN o.delivered_customer_ts::DATE - o.estimated_delivery_dt <= 7   THEN '5. 4-7 days late'
         WHEN o.delivered_customer_ts::DATE - o.estimated_delivery_dt <= 14  THEN '6. 8-14 days late'
         ELSE '7. 15+ days late' END,
    CASE WHEN COALESCE(i.item_value, 0) = 0 THEN '0. No items'
         WHEN i.item_value < 50  THEN '1. < R$50'
         WHEN i.item_value < 100 THEN '2. R$50-99'
         WHEN i.item_value < 200 THEN '3. R$100-199'
         WHEN i.item_value < 500 THEN '4. R$200-499'
         ELSE '5. R$500+' END,
    r.review_score,
    NULL,
    0
FROM stg_orders o
JOIN stg_customers c ON c.customer_id = o.customer_id
LEFT JOIN (
    SELECT order_id,
           COUNT(*)                  AS items_count,
           COUNT(DISTINCT seller_id) AS sellers_count,
           SUM(price)                AS item_value,
           SUM(freight_value)        AS freight_value
    FROM stg_order_items
    GROUP BY order_id
) i ON i.order_id = o.order_id
LEFT JOIN (
    SELECT order_id,
           SUM(payment_value)        AS payment_value,
           MAX(payment_installments) AS max_installments
    FROM stg_order_payments
    GROUP BY order_id
) p ON p.order_id = o.order_id
LEFT JOIN (                           -- payment type that paid the largest share
    SELECT order_id, payment_type
    FROM (
        SELECT order_id, payment_type,
               ROW_NUMBER() OVER (PARTITION BY order_id
                                  ORDER BY payment_value DESC, payment_sequential) AS rn
        FROM stg_order_payments
    ) x
    WHERE rn = 1
) pm ON pm.order_id = o.order_id
LEFT JOIN stg_order_reviews r ON r.order_id = o.order_id;

-- Number each person's valid orders in time order (1st, 2nd, 3rd ...)
UPDATE fact_orders f
SET    customer_order_number = s.n,
       is_repeat_order       = CASE WHEN s.n > 1 THEN 1 ELSE 0 END
FROM (
    SELECT order_id,
           ROW_NUMBER() OVER (PARTITION BY customer_unique_id ORDER BY purchase_ts, order_id) AS n
    FROM fact_orders
    WHERE is_valid_sale = 1
) s
WHERE s.order_id = f.order_id;

CREATE INDEX ix_fo_customer ON fact_orders (customer_unique_id);
CREATE INDEX ix_fo_date     ON fact_orders (purchase_date_key);

-- ---------------------------------------------------------------------
-- 3. fact_order_items  (item grain: category and seller analysis)
-- ---------------------------------------------------------------------
CREATE TABLE fact_order_items (
    order_id            CHAR(32)      NOT NULL,
    order_item_id       INT           NOT NULL,
    product_id          CHAR(32)      NOT NULL,
    seller_id           CHAR(32)      NOT NULL,
    customer_unique_id  CHAR(32)      NOT NULL,
    purchase_date_key   INT           NOT NULL,
    is_valid_sale       SMALLINT      NOT NULL,
    in_analysis_window  SMALLINT      NOT NULL,
    price               NUMERIC(10,2) NOT NULL,
    freight_value       NUMERIC(10,2) NOT NULL,
    delivery_status     VARCHAR(15)   NOT NULL,
    delay_days          INT,
    review_score        SMALLINT,
    PRIMARY KEY (order_id, order_item_id)
);
INSERT INTO fact_order_items
SELECT  i.order_id, i.order_item_id, i.product_id, i.seller_id,
        f.customer_unique_id, f.purchase_date_key, f.is_valid_sale, f.in_analysis_window,
        i.price, i.freight_value, f.delivery_status, f.delay_days, f.review_score
FROM stg_order_items i
JOIN fact_orders f ON f.order_id = i.order_id;
CREATE INDEX ix_foi_seller  ON fact_order_items (seller_id);
CREATE INDEX ix_foi_product ON fact_order_items (product_id);

-- ---------------------------------------------------------------------
-- 4. fact_payments  (payment grain: payment mix and instalments)
-- ---------------------------------------------------------------------
CREATE TABLE fact_payments (
    order_id              CHAR(32)      NOT NULL,
    payment_sequential    INT           NOT NULL,
    customer_unique_id    CHAR(32)      NOT NULL,
    purchase_date_key     INT           NOT NULL,
    is_valid_sale         SMALLINT      NOT NULL,
    in_analysis_window    SMALLINT      NOT NULL,
    payment_type          VARCHAR(15)   NOT NULL,
    payment_installments  INT           NOT NULL,
    installment_band      VARCHAR(12)   NOT NULL,
    payment_value         NUMERIC(10,2) NOT NULL,
    PRIMARY KEY (order_id, payment_sequential)
);
INSERT INTO fact_payments
SELECT  p.order_id, p.payment_sequential, f.customer_unique_id, f.purchase_date_key,
        f.is_valid_sale, f.in_analysis_window, p.payment_type, p.payment_installments,
        CASE WHEN p.payment_installments <= 1 THEN '1 (upfront)'
             WHEN p.payment_installments <= 3 THEN '2-3'
             WHEN p.payment_installments <= 6 THEN '4-6'
             ELSE '7+' END,
        p.payment_value
FROM stg_order_payments p
JOIN fact_orders f ON f.order_id = p.order_id;

-- ---------------------------------------------------------------------
-- 5. dim_customer  (one row per real person = customer_unique_id)
-- ---------------------------------------------------------------------
CREATE TABLE dim_customer (
    customer_unique_id  CHAR(32)      PRIMARY KEY,
    city                VARCHAR(60),
    state               CHAR(2),
    state_name          VARCHAR(40),
    region              VARCHAR(15),
    first_order_date    DATE,
    cohort_month        DATE,
    valid_orders        INT           NOT NULL,
    lifetime_gmv        NUMERIC(12,2) NOT NULL,
    customer_type       VARCHAR(12)   NOT NULL       -- One-time / Repeat / No purchase
);
INSERT INTO dim_customer
SELECT  loc.customer_unique_id,
        loc.city, loc.state, sr.state_name, sr.region,
        agg.first_order_date,
        DATE_TRUNC('month', agg.first_order_date)::DATE,
        COALESCE(agg.valid_orders, 0),
        COALESCE(agg.lifetime_gmv, 0),
        CASE WHEN COALESCE(agg.valid_orders, 0) = 0 THEN 'No purchase'
             WHEN agg.valid_orders = 1 THEN 'One-time'
             ELSE 'Repeat' END
FROM (   -- location from the person's most recent order
    SELECT customer_unique_id, city, state
    FROM (
        SELECT c.customer_unique_id, c.city, c.state,
               ROW_NUMBER() OVER (PARTITION BY c.customer_unique_id
                                  ORDER BY o.purchase_ts DESC, o.order_id) AS rn
        FROM stg_customers c
        JOIN stg_orders o ON o.customer_id = c.customer_id
    ) x
    WHERE rn = 1
) loc
LEFT JOIN ref_state_region sr ON sr.state = loc.state
LEFT JOIN (
    SELECT customer_unique_id,
           MIN(purchase_ts)::DATE AS first_order_date,
           COUNT(*)               AS valid_orders,
           SUM(item_value)        AS lifetime_gmv
    FROM fact_orders
    WHERE is_valid_sale = 1
    GROUP BY customer_unique_id
) agg ON agg.customer_unique_id = loc.customer_unique_id;

-- ---------------------------------------------------------------------
-- 6. dim_seller  (the B2B customers of Olist)
-- ---------------------------------------------------------------------
CREATE TABLE dim_seller (
    seller_id          CHAR(32)    PRIMARY KEY,
    seller_short_id    CHAR(8)     NOT NULL,         -- readable label for visuals
    city               VARCHAR(60),
    state              CHAR(2),
    state_name         VARCHAR(40),
    region             VARCHAR(15),
    first_sale_date    DATE,
    last_sale_date     DATE
);
INSERT INTO dim_seller
SELECT  s.seller_id,
        LEFT(s.seller_id, 8),
        s.city, s.state, sr.state_name, sr.region,
        a.first_sale_date, a.last_sale_date
FROM stg_sellers s
LEFT JOIN ref_state_region sr ON sr.state = s.state
LEFT JOIN (
    SELECT i.seller_id,
           MIN(f.purchase_ts)::DATE AS first_sale_date,
           MAX(f.purchase_ts)::DATE AS last_sale_date
    FROM stg_order_items i
    JOIN fact_orders f ON f.order_id = i.order_id AND f.is_valid_sale = 1
    GROUP BY i.seller_id
) a ON a.seller_id = s.seller_id;

-- ---------------------------------------------------------------------
-- 7. dim_product
-- ---------------------------------------------------------------------
CREATE TABLE dim_product (
    product_id        CHAR(32)    PRIMARY KEY,
    category          VARCHAR(60) NOT NULL,
    category_pt       VARCHAR(60),
    photos_qty        INT,
    weight_g          INT,
    volume_cm3        INT,
    weight_band       VARCHAR(12) NOT NULL
);
INSERT INTO dim_product
SELECT  product_id, category, category_pt, product_photos_qty, weight_g,
        length_cm * height_cm * width_cm,
        CASE WHEN weight_g IS NULL  THEN 'unknown'
             WHEN weight_g < 500    THEN '< 0.5 kg'
             WHEN weight_g < 2000   THEN '0.5-2 kg'
             WHEN weight_g < 10000  THEN '2-10 kg'
             ELSE '10+ kg' END
FROM stg_products;

-- ---------------------------------------------------------------------
-- 8. Model checks
-- ---------------------------------------------------------------------
SELECT 'fact_orders' AS table_name, COUNT(*) AS row_count FROM fact_orders
UNION ALL SELECT 'fact_order_items', COUNT(*) FROM fact_order_items
UNION ALL SELECT 'fact_payments',    COUNT(*) FROM fact_payments
UNION ALL SELECT 'dim_customer',     COUNT(*) FROM dim_customer
UNION ALL SELECT 'dim_seller',       COUNT(*) FROM dim_seller
UNION ALL SELECT 'dim_product',      COUNT(*) FROM dim_product
UNION ALL SELECT 'dim_date',         COUNT(*) FROM dim_date;

-- GMV in the star schema must equal GMV in staging (should return 0.00)
SELECT (SELECT SUM(price) FROM stg_order_items)
     - (SELECT SUM(item_value) FROM fact_orders) AS gmv_difference;
