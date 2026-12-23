/* =====================================================================
   04_powerbi_views.sql
   Small, pre-aggregated views for the Power BI pages that are hard
   (or slow) to build with DAX alone. Import them next to the star schema.
   Run while connected to olist_db (after 02_star_schema.sql).
   ===================================================================== */

DROP VIEW IF EXISTS vw_seller_scorecard, vw_customer_rfm, vw_cohort_retention;

-- ---------------------------------------------------------------------
-- vw_seller_scorecard : one row per seller, used by the Seller page
-- and the Seller drill-through page
-- ---------------------------------------------------------------------
CREATE VIEW vw_seller_scorecard AS
SELECT  s.seller_id,
        s.seller_short_id,
        s.state,
        s.region,
        s.first_sale_date,
        s.last_sale_date,
        COUNT(DISTINCT i.order_id)                                        AS orders,
        SUM(i.price)                                                      AS gmv,
        SUM(i.freight_value)                                              AS freight,
        AVG(i.review_score)                                               AS avg_review,
        100 * AVG(CASE WHEN i.delivery_status = 'Late' THEN 1 ELSE 0 END) AS late_pct,
        CASE WHEN s.last_sale_date < '2018-06-01' THEN 'Churned' ELSE 'Active' END AS activity_status,
        CASE WHEN 100 * AVG(CASE WHEN i.delivery_status = 'Late' THEN 1 ELSE 0 END) > 10
               OR AVG(i.review_score) < 3.8 THEN 'At risk' ELSE 'Healthy' END   AS service_status
FROM dim_seller s
JOIN fact_order_items i ON i.seller_id = s.seller_id
WHERE i.in_analysis_window = 1 AND i.is_valid_sale = 1
GROUP BY s.seller_id, s.seller_short_id, s.state, s.region, s.first_sale_date, s.last_sale_date;

-- ---------------------------------------------------------------------
-- vw_customer_rfm : one row per customer with RFM scores and segment
-- ---------------------------------------------------------------------
CREATE VIEW vw_customer_rfm AS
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
    SELECT rfm.*,
           NTILE(5) OVER (ORDER BY recency_days DESC, customer_unique_id) AS r_score,
           CASE WHEN frequency >= 3 THEN 3 WHEN frequency = 2 THEN 2 ELSE 1 END AS f_score,
           NTILE(5) OVER (ORDER BY monetary, customer_unique_id)          AS m_score
    FROM rfm
)
SELECT  customer_unique_id, recency_days, frequency, monetary, r_score, f_score, m_score,
        CASE WHEN f_score >= 2 AND r_score >= 4  THEN 'Loyal & active'
             WHEN f_score >= 2                    THEN 'Repeat, slipping'
             WHEN r_score >= 4 AND m_score >= 4   THEN 'New high-value'
             WHEN r_score >= 4                    THEN 'New low-value'
             WHEN m_score >= 4                    THEN 'Lapsed high-value'
             ELSE                                      'Lapsed low-value' END AS rfm_segment
FROM scored;

-- ---------------------------------------------------------------------
-- vw_cohort_retention : long format (cohort x month number) for a
-- Power BI matrix heatmap
-- ---------------------------------------------------------------------
CREATE VIEW vw_cohort_retention AS
WITH act AS (
    SELECT c.cohort_month,
           f.customer_unique_id,
           ((EXTRACT(YEAR FROM f.purchase_ts) - EXTRACT(YEAR FROM c.cohort_month)) * 12
                 + EXTRACT(MONTH FROM f.purchase_ts) - EXTRACT(MONTH FROM c.cohort_month))::INT AS month_n
    FROM fact_orders f
    JOIN dim_customer c ON c.customer_unique_id = f.customer_unique_id
    WHERE f.is_valid_sale = 1
      AND c.cohort_month BETWEEN '2017-01-01' AND '2018-08-01'
      AND f.purchase_ts < '2018-09-01'
),
size AS (
    SELECT cohort_month, COUNT(DISTINCT customer_unique_id) AS cohort_customers
    FROM act WHERE month_n = 0 GROUP BY cohort_month
)
SELECT  a.cohort_month,
        a.month_n,
        s.cohort_customers,
        COUNT(DISTINCT a.customer_unique_id)                         AS active_customers,
        ROUND(COUNT(DISTINCT a.customer_unique_id)::NUMERIC / s.cohort_customers, 6)    AS retention_rate
FROM act a
JOIN size s ON s.cohort_month = a.cohort_month
GROUP BY a.cohort_month, a.month_n, s.cohort_customers;

-- Check
SELECT 'vw_seller_scorecard' AS view_name, COUNT(*) AS row_count FROM vw_seller_scorecard
UNION ALL SELECT 'vw_customer_rfm',     COUNT(*) FROM vw_customer_rfm
UNION ALL SELECT 'vw_cohort_retention', COUNT(*) FROM vw_cohort_retention;