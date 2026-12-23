/* =====================================================================
   03_business_queries.sql
   Answers the 6 business questions from the Problem Statement document.
   All queries read the star schema (02_star_schema.sql). PostgreSQL.
   Standard filter used everywhere:
       in_analysis_window = 1   -> Jan 2017 to Aug 2018 (complete months)
       is_valid_sale      = 1   -> excludes canceled / unavailable orders
   SQL skills shown: CTEs, window functions (LAG, SUM OVER, RANK, NTILE,
   ROW_NUMBER), CASE bucketing, self-joins for cohorts, conditional aggregation.
   ===================================================================== */

-- Q1.1 Headline KPIs
SELECT  COUNT(*)                                        AS orders,
        COUNT(DISTINCT customer_unique_id)              AS customers,
        ROUND(SUM(item_value), 0)                       AS gmv,
        ROUND(SUM(freight_value), 0)                    AS freight,
        ROUND(AVG(item_value), 2)                       AS avg_order_value,
        ROUND(AVG(review_score), 2)                     AS avg_review_score
FROM fact_orders
WHERE in_analysis_window = 1 AND is_valid_sale = 1;

-- Q1.2 Monthly GMV with month-on-month growth and running total
WITH monthly AS (
    SELECT d.month_start,
           SUM(f.item_value) AS gmv,
           COUNT(*)          AS orders
    FROM fact_orders f
    JOIN dim_date d ON d.date_key = f.purchase_date_key
    WHERE f.in_analysis_window = 1 AND f.is_valid_sale = 1
    GROUP BY d.month_start
)
SELECT  month_start,
        orders,
        ROUND(gmv, 0)                                                   AS gmv,
        ROUND(100 * (gmv / LAG(gmv) OVER (ORDER BY month_start) - 1), 1) AS mom_growth_pct,
        ROUND(SUM(gmv) OVER (ORDER BY month_start), 0)                  AS running_gmv
FROM monthly
ORDER BY month_start;

-- Q1.3 Year-on-year: Jan-Aug 2018 vs Jan-Aug 2017
SELECT  ROUND(SUM(CASE WHEN d.year = 2017 THEN f.item_value END), 0) AS gmv_jan_aug_2017,
        ROUND(SUM(CASE WHEN d.year = 2018 THEN f.item_value END), 0) AS gmv_jan_aug_2018,
        ROUND(100 * (SUM(CASE WHEN d.year = 2018 THEN f.item_value END)
                   / SUM(CASE WHEN d.year = 2017 THEN f.item_value END) - 1), 1) AS yoy_growth_pct
FROM fact_orders f
JOIN dim_date d ON d.date_key = f.purchase_date_key
WHERE f.is_valid_sale = 1 AND d.month_num <= 8 AND d.year IN (2017, 2018);

-- Q1.4 Top 10 categories: GMV share and cumulative share (Pareto)
WITH cat AS (
    SELECT p.category,
           SUM(i.price)               AS gmv,
           COUNT(DISTINCT i.order_id) AS orders
    FROM fact_order_items i
    JOIN dim_product p ON p.product_id = i.product_id
    WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
    GROUP BY p.category
)
SELECT  category,
        orders,
        ROUND(gmv, 0)                                                              AS gmv,
        ROUND(100 * gmv / SUM(gmv) OVER (), 1)                                     AS gmv_share_pct,
        ROUND(100 * SUM(gmv) OVER (ORDER BY gmv DESC) / SUM(gmv) OVER (), 1)       AS cumulative_share_pct
FROM cat
ORDER BY gmv DESC
LIMIT 10;

-- Q1.5 GMV by customer region
SELECT  c.region,
        COUNT(*)                                          AS orders,
        ROUND(SUM(f.item_value), 0)                       AS gmv,
        ROUND(100 * SUM(f.item_value) / SUM(SUM(f.item_value)) OVER (), 1) AS gmv_share_pct,
        ROUND(AVG(f.item_value), 2)                       AS avg_order_value
FROM fact_orders f
JOIN dim_customer c ON c.customer_unique_id = f.customer_unique_id
WHERE f.in_analysis_window = 1 AND f.is_valid_sale = 1
GROUP BY c.region
ORDER BY gmv DESC;

-- Q2.1 Late rate and review score: on time vs late
SELECT  delivery_status,
        COUNT(*)                                                  AS orders,
        ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)          AS pct_of_orders,
        ROUND(AVG(review_score), 2)                               AS avg_review,
        ROUND(100 * AVG(CASE WHEN review_score <= 2 THEN 1 ELSE 0 END), 1) AS pct_bad_reviews,
        ROUND(AVG(delivery_days), 1)                              AS avg_delivery_days
FROM fact_orders
WHERE in_analysis_window = 1 AND delivery_status IN ('On time', 'Late')
GROUP BY delivery_status;

-- Q2.2 Review score by size of delay (delay_bucket is built in 02_star_schema.sql)
SELECT  delay_bucket,
        COUNT(*)                                                      AS orders,
        ROUND(AVG(review_score), 2)                                   AS avg_review,
        ROUND(100 * AVG(CASE WHEN review_score = 1 THEN 1 ELSE 0 END), 1) AS pct_one_star
FROM fact_orders
WHERE in_analysis_window = 1 AND delivery_status IN ('On time', 'Late')
GROUP BY delay_bucket
ORDER BY delay_bucket;

-- Q2.3 Worst customer states for late delivery (states with 300+ orders), ranked
WITH s AS (
    SELECT c.state, c.state_name, c.region,
           COUNT(*)                                                    AS orders,
           100 * AVG(CASE WHEN f.delivery_status = 'Late' THEN 1 ELSE 0 END) AS late_pct,
           AVG(f.delivery_days)                                        AS avg_delivery_days,
           AVG(f.promised_days)                                        AS avg_promised_days
    FROM fact_orders f
    JOIN dim_customer c ON c.customer_unique_id = f.customer_unique_id
    WHERE f.in_analysis_window = 1 AND f.delivery_status IN ('On time', 'Late')
    GROUP BY c.state, c.state_name, c.region
    HAVING COUNT(*) >= 300
)
SELECT  RANK() OVER (ORDER BY late_pct DESC) AS late_rank,
        state, state_name, region, orders,
        ROUND(late_pct, 1)          AS late_pct,
        ROUND(avg_delivery_days, 1) AS avg_delivery_days,
        ROUND(avg_promised_days, 1) AS avg_promised_days
FROM s
ORDER BY late_rank
LIMIT 10;

-- Q2.4 Routes: seller region -> customer region (single-seller orders)
WITH single_seller AS (
    SELECT f.order_id, f.delivery_status, f.delivery_days, f.review_score,
           MIN(i.seller_id) AS seller_id
    FROM fact_orders f
    JOIN fact_order_items i ON i.order_id = f.order_id
    WHERE f.in_analysis_window = 1 AND f.delivery_status IN ('On time', 'Late') AND f.sellers_count = 1
    GROUP BY f.order_id, f.delivery_status, f.delivery_days, f.review_score
)
SELECT  s.region                                                     AS seller_region,
        c.region                                                     AS customer_region,
        COUNT(*)                                                     AS orders,
        ROUND(100 * AVG(CASE WHEN o.delivery_status = 'Late' THEN 1 ELSE 0 END), 1) AS late_pct,
        ROUND(AVG(o.delivery_days), 1)                               AS avg_delivery_days,
        ROUND(AVG(o.review_score), 2)                                AS avg_review
FROM single_seller o
JOIN fact_orders f   ON f.order_id = o.order_id
JOIN dim_seller s    ON s.seller_id = o.seller_id
JOIN dim_customer c  ON c.customer_unique_id = f.customer_unique_id
GROUP BY s.region, c.region
HAVING COUNT(*) >= 500
ORDER BY late_pct DESC;

-- Q2.5 Where is the time lost? Each step of the delivery chain, late vs on time
SELECT  delivery_status,
        ROUND(AVG(approval_hours), 1)            AS avg_approval_hours,
        ROUND(AVG(seller_to_carrier_days), 1)    AS avg_seller_to_carrier_days,
        ROUND(AVG(carrier_to_customer_days), 1)  AS avg_carrier_to_customer_days,
        ROUND(AVG(delivery_days), 1)             AS avg_total_days,
        ROUND(AVG(promised_days), 1)             AS avg_promised_days
FROM fact_orders
WHERE in_analysis_window = 1 AND delivery_status IN ('On time', 'Late')
GROUP BY delivery_status;

-- Q2.6 Business impact: bad reviews caused by lateness
-- (bad reviews on late orders minus what we would expect at the on-time rate)
WITH r AS (
    SELECT  SUM(CASE WHEN delivery_status = 'Late' THEN 1 ELSE 0 END)                       AS late_orders,
            SUM(CASE WHEN delivery_status = 'Late' AND review_score <= 2 THEN 1 ELSE 0 END)  AS late_bad,
            AVG(CASE WHEN delivery_status = 'On time' THEN
                     CASE WHEN review_score <= 2 THEN 1.0 ELSE 0 END END)                   AS ontime_bad_rate,
            SUM(CASE WHEN review_score <= 2 THEN 1 ELSE 0 END)                               AS all_bad
    FROM fact_orders
    WHERE in_analysis_window = 1 AND delivery_status IN ('On time', 'Late')
)
SELECT  late_orders,
        late_bad                                              AS bad_reviews_on_late_orders,
        ROUND(late_orders * ontime_bad_rate, 0)               AS expected_if_on_time,
        ROUND(late_bad - late_orders * ontime_bad_rate, 0)    AS excess_bad_reviews_from_lateness,
        ROUND(100 * (late_bad - late_orders * ontime_bad_rate) / all_bad, 1) AS pct_of_all_bad_reviews
FROM r;


-- Q3.1 One-time vs repeat customers and their share of GMV
SELECT  customer_type,
        COUNT(*)                                                   AS customers,
        ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)           AS pct_customers,
        ROUND(SUM(lifetime_gmv), 0)                                AS gmv,
        ROUND(100 * SUM(lifetime_gmv) / SUM(SUM(lifetime_gmv)) OVER (), 1) AS pct_gmv,
        ROUND(AVG(lifetime_gmv), 2)                                AS avg_lifetime_gmv
FROM dim_customer
WHERE customer_type <> 'No purchase'
GROUP BY customer_type;

-- Q3.2 How long until the second order?
WITH firsts AS (
    SELECT customer_unique_id,
           MAX(CASE WHEN customer_order_number = 1 THEN purchase_ts END) AS first_ts,
           MAX(CASE WHEN customer_order_number = 2 THEN purchase_ts END) AS second_ts
    FROM fact_orders
    WHERE is_valid_sale = 1
    GROUP BY customer_unique_id
    HAVING MAX(customer_order_number) >= 2
)
SELECT  CASE WHEN (second_ts::DATE - first_ts::DATE) = 0   THEN '1. same day'
             WHEN (second_ts::DATE - first_ts::DATE) <= 30  THEN '2. 1-30 days'
             WHEN (second_ts::DATE - first_ts::DATE) <= 90  THEN '3. 31-90 days'
             WHEN (second_ts::DATE - first_ts::DATE) <= 180 THEN '4. 91-180 days'
             ELSE                                          '5. 180+ days' END AS gap_to_second_order,
        COUNT(*)                                                    AS customers,
        ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)            AS pct
FROM firsts
GROUP BY gap_to_second_order
ORDER BY gap_to_second_order;

-- Q3.3 Monthly cohort retention (% of each cohort that ordered again N months later)
WITH cohort_activity AS (
    SELECT c.cohort_month,
           f.customer_unique_id,
           ((EXTRACT(YEAR FROM f.purchase_ts) - EXTRACT(YEAR FROM c.cohort_month)) * 12
                 + EXTRACT(MONTH FROM f.purchase_ts) - EXTRACT(MONTH FROM c.cohort_month))::INT AS month_n
    FROM fact_orders f
    JOIN dim_customer c ON c.customer_unique_id = f.customer_unique_id
    WHERE f.is_valid_sale = 1 AND c.cohort_month BETWEEN '2017-01-01' AND '2018-08-01'
          AND f.purchase_ts < '2018-09-01'
),
cohort_size AS (
    SELECT cohort_month, COUNT(DISTINCT customer_unique_id) AS customers
    FROM cohort_activity WHERE month_n = 0 GROUP BY cohort_month
)
SELECT  a.cohort_month,
        s.customers                                                                               AS cohort_customers,
        ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.month_n = 1 THEN a.customer_unique_id END) / s.customers, 2) AS m1_pct,
        ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.month_n = 2 THEN a.customer_unique_id END) / s.customers, 2) AS m2_pct,
        ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.month_n = 3 THEN a.customer_unique_id END) / s.customers, 2) AS m3_pct,
        ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.month_n = 6 THEN a.customer_unique_id END) / s.customers, 2) AS m6_pct,
        ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.month_n BETWEEN 1 AND 12 THEN a.customer_unique_id END) / s.customers, 2) AS any_repeat_12m_pct
FROM cohort_activity a
JOIN cohort_size s ON s.cohort_month = a.cohort_month
GROUP BY a.cohort_month, s.customers
ORDER BY a.cohort_month;

-- Q3.4 Does the FIRST order experience decide whether a customer returns?
WITH first_orders AS (
    SELECT customer_unique_id, delivery_status, review_score
    FROM fact_orders
    WHERE customer_order_number = 1 AND in_analysis_window = 1
          AND delivery_status IN ('On time', 'Late')
)
SELECT  fo.delivery_status                       AS first_order_delivery,
        CASE WHEN fo.review_score >= 4 THEN '4-5 stars'
             WHEN fo.review_score = 3  THEN '3 stars'
             ELSE '1-2 stars' END                AS first_order_review,
        COUNT(*)                                 AS customers,
        ROUND(100 * AVG(CASE WHEN c.valid_orders >= 2 THEN 1 ELSE 0 END), 2) AS repeat_rate_pct
FROM first_orders fo
JOIN dim_customer c ON c.customer_unique_id = fo.customer_unique_id
GROUP BY first_order_delivery, first_order_review
ORDER BY first_order_delivery, first_order_review;

-- Q3.5 RFM segmentation (reference date = 1 Sep 2018)
WITH rfm AS (
    SELECT customer_unique_id,
           (DATE '2018-09-01' - MAX(purchase_ts)::DATE) AS recency_days,
           COUNT(*)                                 AS frequency,
           SUM(item_value)                          AS monetary
    FROM fact_orders
    WHERE is_valid_sale = 1 AND in_analysis_window = 1
    GROUP BY customer_unique_id
),
scored AS (
    SELECT *,
           NTILE(5) OVER (ORDER BY recency_days DESC, customer_unique_id) AS r_score,   -- 5 = most recent
           CASE WHEN frequency >= 3 THEN 3 WHEN frequency = 2 THEN 2 ELSE 1 END AS f_score,
           NTILE(5) OVER (ORDER BY monetary, customer_unique_id)          AS m_score    -- 5 = highest spend
    FROM rfm
)
SELECT  CASE WHEN f_score >= 2 AND r_score >= 4               THEN '1. Loyal & active'
             WHEN f_score >= 2                                 THEN '2. Repeat, slipping'
             WHEN r_score >= 4 AND m_score >= 4                THEN '3. New high-value'
             WHEN r_score >= 4                                 THEN '4. New low-value'
             WHEN m_score >= 4                                 THEN '5. Lapsed high-value'
             ELSE                                                   '6. Lapsed low-value' END AS segment,
        COUNT(*)                         AS customers,
        ROUND(AVG(recency_days), 0)      AS avg_recency_days,
        ROUND(AVG(frequency), 2)         AS avg_orders,
        ROUND(AVG(monetary), 2)          AS avg_spend,
        ROUND(SUM(monetary), 0)          AS total_gmv
FROM scored
GROUP BY segment
ORDER BY segment;

-- Q4.1 Seller concentration: GMV share by seller percentile band
WITH s AS (
    SELECT seller_id, SUM(price) AS gmv
    FROM fact_order_items
    WHERE in_analysis_window = 1 AND is_valid_sale = 1
    GROUP BY seller_id
),
ranked AS (
    SELECT seller_id, gmv, NTILE(10) OVER (ORDER BY gmv DESC) AS decile
    FROM s
)
SELECT  CASE WHEN decile = 1 THEN '1. Top 10%'
             WHEN decile = 2 THEN '2. Next 10%'
             WHEN decile <= 5 THEN '3. 21-50%'
             ELSE '4. Bottom 50%' END                         AS seller_band,
        COUNT(*)                                              AS sellers,
        ROUND(SUM(gmv), 0)                                    AS gmv,
        ROUND(100 * SUM(gmv) / SUM(SUM(gmv)) OVER (), 1)      AS pct_gmv
FROM ranked
GROUP BY seller_band
ORDER BY seller_band;

-- Q4.2 Seller scorecard: top 20 sellers by GMV with service quality and a risk flag
WITH sc AS (
    SELECT i.seller_id,
           COUNT(DISTINCT i.order_id)                                        AS orders,
           SUM(i.price)                                                      AS gmv,
           AVG(i.review_score)                                               AS avg_review,
           100 * AVG(CASE WHEN i.delivery_status = 'Late' THEN 1 ELSE 0 END) AS late_pct
    FROM fact_order_items i
    WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
    GROUP BY i.seller_id
)
SELECT  RANK() OVER (ORDER BY sc.gmv DESC)  AS gmv_rank,
        s.seller_short_id, s.state,
        sc.orders,
        ROUND(sc.gmv, 0)                    AS gmv,
        ROUND(sc.avg_review, 2)             AS avg_review,
        ROUND(sc.late_pct, 1)               AS late_pct,
        CASE WHEN sc.late_pct > 10 OR sc.avg_review < 3.8 THEN 'At risk' ELSE 'Healthy' END AS status
FROM sc
JOIN dim_seller s ON s.seller_id = sc.seller_id
ORDER BY gmv_rank
LIMIT 20;

-- Q4.3 Seller churn: sellers with no sale in Jun-Aug 2018 and the GMV they used to bring
WITH s AS (
    SELECT seller_id,
           MAX(d.full_date)                                                         AS last_sale,
           SUM(CASE WHEN d.full_date >= '2017-06-01' AND d.full_date < '2018-06-01' THEN price END) AS gmv_prior_12m
    FROM fact_order_items i
    JOIN dim_date d ON d.date_key = i.purchase_date_key
    WHERE i.is_valid_sale = 1 AND i.in_analysis_window = 1
    GROUP BY seller_id
)
SELECT  CASE WHEN last_sale >= '2018-06-01' THEN 'Active (sold Jun-Aug 2018)'
             ELSE 'Churned (no sale Jun-Aug 2018)' END   AS seller_status,
        COUNT(*)                                         AS sellers,
        ROUND(SUM(COALESCE(gmv_prior_12m, 0)), 0)        AS gmv_prior_12m,
        ROUND(100 * SUM(COALESCE(gmv_prior_12m, 0)) / SUM(SUM(COALESCE(gmv_prior_12m, 0))) OVER (), 1) AS pct_gmv_prior_12m
FROM s
GROUP BY seller_status;

-- Q4.4 Seller base growth: new and active sellers per month
WITH active AS (
    SELECT d.month_start, COUNT(DISTINCT i.seller_id) AS active_sellers
    FROM fact_order_items i
    JOIN dim_date d ON d.date_key = i.purchase_date_key
    WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
    GROUP BY d.month_start
),
new_s AS (
    SELECT DATE_TRUNC('month', first_sale_date)::DATE AS month_start, COUNT(*) AS new_sellers
    FROM dim_seller
    WHERE first_sale_date IS NOT NULL
    GROUP BY DATE_TRUNC('month', first_sale_date)::DATE
)
SELECT a.month_start, a.active_sellers, COALESCE(n.new_sellers, 0) AS new_sellers
FROM active a
LEFT JOIN new_s n ON n.month_start = a.month_start
ORDER BY a.month_start;

-- Q5.1 Freight as % of product value by category (500+ item lines)
SELECT  p.category,
        COUNT(*)                                        AS item_lines,
        ROUND(SUM(i.price), 0)                          AS gmv,
        ROUND(SUM(i.freight_value), 0)                  AS freight,
        ROUND(100 * SUM(i.freight_value) / SUM(i.price), 1) AS freight_pct
FROM fact_order_items i
JOIN dim_product p ON p.product_id = i.product_id
WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
GROUP BY p.category
HAVING COUNT(*) >= 500
ORDER BY freight_pct DESC
LIMIT 10;

-- Q5.2 Freight burden by order value band: are cheap orders killed by shipping?
SELECT  order_value_band,
        COUNT(*)                                                    AS orders,
        ROUND(AVG(freight_value), 2)                                AS avg_freight,
        ROUND(100 * SUM(freight_value) / SUM(item_value), 1)        AS freight_pct,
        ROUND(100 * AVG(CASE WHEN freight_value > 0.5 * item_value THEN 1 ELSE 0 END), 1) AS pct_orders_freight_over_half,
        ROUND(AVG(review_score), 2)                                 AS avg_review
FROM fact_orders
WHERE in_analysis_window = 1 AND is_valid_sale = 1 AND item_value > 0
GROUP BY order_value_band
ORDER BY order_value_band;

-- Q5.3 Freight by customer region: same-state vs cross-state shipping
SELECT  c.region                                                      AS customer_region,
        CASE WHEN s.state = c.state THEN 'Same state' ELSE 'Cross state' END AS route,
        COUNT(*)                                                      AS item_lines,
        ROUND(AVG(i.freight_value), 2)                                AS avg_freight,
        ROUND(100 * SUM(i.freight_value) / SUM(i.price), 1)           AS freight_pct
FROM fact_order_items i
JOIN dim_customer c ON c.customer_unique_id = i.customer_unique_id
JOIN dim_seller s   ON s.seller_id = i.seller_id
WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
GROUP BY customer_region, route
ORDER BY customer_region, route;


/* =====================================================================
   BQ6. PAYMENTS (Finance): How do customers pay, and what does it mean for cash flow?
   ===================================================================== */

-- Q6.1 Payment mix
SELECT  payment_type,
        COUNT(*)                                                  AS payments,
        ROUND(SUM(payment_value), 0)                              AS value,
        ROUND(100 * SUM(payment_value) / SUM(SUM(payment_value)) OVER (), 1) AS pct_value,
        ROUND(AVG(payment_value), 2)                              AS avg_payment
FROM fact_payments
WHERE in_analysis_window = 1 AND is_valid_sale = 1
GROUP BY payment_type
ORDER BY value DESC;

-- Q6.2 Credit-card instalments: share of value collected later
SELECT  installment_band,
        COUNT(*)                                                  AS payments,
        ROUND(SUM(payment_value), 0)                              AS value,
        ROUND(100 * SUM(payment_value) / SUM(SUM(payment_value)) OVER (), 1) AS pct_card_value,
        ROUND(AVG(payment_value), 2)                              AS avg_ticket
FROM fact_payments
WHERE in_analysis_window = 1 AND is_valid_sale = 1 AND payment_type = 'credit_card'
GROUP BY installment_band
ORDER BY installment_band;

-- Q6.3 Instalment use by category (top 10 GMV categories)
WITH top_cat AS (
    SELECT p.category
    FROM fact_order_items i JOIN dim_product p ON p.product_id = i.product_id
    WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
    GROUP BY p.category ORDER BY SUM(i.price) DESC LIMIT 10
),
order_cat AS (   -- category of the most expensive item in each order
    SELECT order_id, category
    FROM (
        SELECT i.order_id, p.category,
               ROW_NUMBER() OVER (PARTITION BY i.order_id ORDER BY i.price DESC, i.order_item_id) AS rn
        FROM fact_order_items i JOIN dim_product p ON p.product_id = i.product_id
    ) x WHERE rn = 1
)
SELECT  oc.category,
        COUNT(*)                                                         AS orders,
        ROUND(AVG(f.item_value), 2)                                      AS avg_order_value,
        ROUND(AVG(f.max_installments), 1)                                AS avg_installments,
        ROUND(100 * AVG(CASE WHEN f.max_installments >= 2 THEN 1 ELSE 0 END), 1) AS pct_orders_in_installments
FROM fact_orders f
JOIN order_cat oc ON oc.order_id = f.order_id
WHERE f.in_analysis_window = 1 AND f.is_valid_sale = 1
  AND oc.category IN (SELECT category FROM top_cat)
GROUP BY oc.category
ORDER BY avg_installments DESC;