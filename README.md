# Olist E-commerce Analytics: Python · PostgreSQL · Power BI

**What 100,000 real marketplace orders reveal about growth, late deliveries, customer retention and seller risk, and what the business should do about it.**

End-to-end analytics project on real company data: Python (Jupyter in VS Code) for data understanding and EDA, PostgreSQL for cleaning, a star-schema data model and 26 business queries, and an interactive 5-page Power BI dashboard.

![Executive Overview](images/dashboard_executive.png)
<!-- Add your dashboard screenshots to images/ with these names, or a short GIF as images/dashboard.gif -->

---

## Table of Contents
- [Business Problem](#business-problem)
- [Dataset](#dataset)
- [Architecture](#architecture)
- [Tech Stack](#tech-stack)
- [Data Cleaning (Python audit → SQL rules)](#data-cleaning-python-audit--sql-rules)
- [Data Model](#data-model)
- [Dashboard](#dashboard)
- [Key Findings](#key-findings)
- [Recommendations](#recommendations)
- [Technical Highlights](#technical-highlights)
- [Repository Structure](#repository-structure)
- [How to Run](#how-to-run)
- [Limitations and Next Steps](#limitations-and-next-steps)

---

## Business Problem

Olist is a Brazilian marketplace that connects small sellers to large online marketplaces, a **B2B2C** model: sellers are Olist's paying customers, shoppers are their customers. The business grew fast in 2017–2018, but leadership could not see what protects that growth and what puts it at risk.

**Key question:**
> How can Olist use its order, delivery, customer, seller and payment data to protect growth, raise customer satisfaction and decide where to invest in logistics, retention and seller management?

| # | Business question | Stakeholder |
|---|---|---|
| BQ1 | How fast is the business growing, and which categories and regions drive it? | CEO, Finance |
| BQ2 | Do late deliveries hurt review scores, and where are delays concentrated? | Head of Operations |
| BQ3 | Do customers come back, and does the first-order experience matter? | Head of Marketing |
| BQ4 | Which sellers drive revenue, which put it at risk, and how many stop selling? | Head of Marketplace |
| BQ5 | Where does freight make orders expensive for customers? | Finance |
| BQ6 | How do customers pay, and how much revenue is collected over instalments? | Finance |

Full brief: [`docs/Business_Problem_Statement.pdf`](docs/)

---

## Dataset

- **Source:** [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) (Kaggle, real anonymised data)
- **8 related tables:** orders, customers, order items, payments, reviews, products, sellers, category translation (geolocation not used)
- **Analysis window:** Jan 2017 – Aug 2018 (20 complete months). 2016 and Sep–Oct 2018 have too few orders.

| In scope | Value |
|---|---|
| Valid orders | 97,905 |
| Customers (unique people) | 94,703 |
| GMV (product revenue) | R$ 13.45 M |
| Active sellers | 3,029 |

---

## Architecture

```
Kaggle CSVs ──► Jupyter notebook (EDA, data-quality audit, cleaning rules)
     │
     └──► Python loader (pandas + SQLAlchemy) ──► PostgreSQL  raw_*   bronze: loaded as text
                                                        │  01_staging_clean.sql
                                                        ▼
                                                   stg_*         silver: typed, cleaned, de-duplicated
                                                        │  02_star_schema.sql
                                                        ▼
                                                   Star schema   gold: 3 facts + 4 dimensions
                                    ┌───────────────────┼─────────────────────┐
                                    ▼                   ▼                     ▼
                         03_business_queries.sql   04_powerbi_views.sql    Power BI
                         (26 SQL answers)          (scorecard, RFM,        (5 pages, ~70 DAX measures)
                                                    cohort views)
```

Python decides the cleaning rules, SQL applies them once, and Power BI reads the same star schema, so every number matches across notebook, SQL and dashboard.

---

## Tech Stack

| Stage | Tools |
|---|---|
| Data understanding and EDA | Python, pandas, matplotlib, seaborn, Jupyter (VS Code) |
| Loading | SQLAlchemy, psycopg2 |
| Cleaning, data modelling, analysis | PostgreSQL (CTEs, window functions, `generate_series`, views) |
| Dashboard | Power BI Desktop (Power Query, DAX, field parameters, what-if parameters) |
| Version control | Git, GitHub |

---

## Data Cleaning (Python audit → SQL rules)

Every issue was found in the notebook, then fixed in `sql/01_staging_clean.sql`. **No rows were deleted or imputed**: problem rows are flagged so each metric uses only the rows that make sense for it.

| # | Issue found | Size | Rule applied |
|---|---|---|---|
| 1 | `customer_id` is created per order, not per person | 99,441 ids vs 96,096 people | `customer_unique_id` is the customer key |
| 2 | Several reviews for one order, `review_id` not unique | 547 orders | Keep the latest answered review per order (`ROW_NUMBER`) |
| 3 | Missing delivery / approval dates | 2,965 / 160 orders | Explained by order status. Kept and labelled, never imputed |
| 4 | Delivered orders with a missing timestamp | 23 orders | Kept for revenue, excluded only from the metric they break |
| 5 | Orders stuck at "shipped", all past their estimated date | 1,107 orders | Treated as unconfirmed deliveries (1.1%) |
| 6 | Products with no category, 2 untranslated categories | 610 products | `unknown`, plus manual translations |
| 7 | Orders with no items | 775 (mostly unavailable / canceled) | Kept, excluded from GMV |
| 8 | Impossible values | 2 payments with 0 instalments, 4 products at 0 g | Set to 1 / NULL |
| 9 | Real outliers (prices up to R$ 6,735, deliveries up to 209 days) | — | Kept: they are genuine and part of the story |
| 10 | Canceled and unavailable orders | 1,234 orders | Flag `is_valid_sale = 0`, excluded from revenue |

**Reconciliation:** GMV in the star schema equals GMV in the raw data exactly (`gmv_difference = 0.00`).

---

## Data Model

![Data model](images/data_model.png)
<!-- Screenshot of Power BI Model view -->

| Table | Grain | Purpose |
|---|---|---|
| `fact_orders` | one order | delivery metrics, delay bucket, review, customer order number, flags |
| `fact_order_items` | one item line | GMV, freight, product and seller analysis |
| `fact_payments` | one payment | payment mix and instalments |
| `dim_customer` | one real person | region, cohort month, one-time vs repeat, RFM segment |
| `dim_seller` | one seller | region, first and last sale |
| `dim_product` | one product | English category, weight band |
| `dim_date` | one day | calendar for time intelligence |
| `vw_seller_scorecard`, `vw_customer_rfm`, `vw_cohort_retention` | pre-aggregated views | seller risk, RFM segments, cohort heatmap |

Three fact tables keep each grain separate, so item-level and payment-level sums never double count orders. There are no fact-to-fact relationships: item-level filters reach `fact_orders` through `TREATAS` in DAX.

---

## Dashboard

Five pages with synced slicers (period, customer region, product category), sidebar navigation and a reset button. Every KPI card has a dynamic subtitle that recalculates with the slicers.

| Page | What it answers | Highlights |
|---|---|---|
| **1. Executive Overview** | Is the business growing, and what drives it? | KPI cards with YTD-vs-last-year growth, monthly trend with a **GMV / Orders / AOV switch** (field parameter), top categories, GMV by region, key findings |
| **2. Delivery & Satisfaction** | Do late deliveries hurt ratings, and where? | Review score by delay bucket, late rate by state, **seller-region × customer-region heatmap**, time lost per delivery step, **what-if slider** for cutting late orders |
| **3. Customers & Retention** | Do customers come back? | **Cohort retention heatmap**, RFM segments, time to second order, repeat rate by first-order experience |
| **4. Sellers (B2B)** | Which sellers drive revenue and which put it at risk? | **Seller risk matrix** (late % vs review, bubble = GMV), revenue concentration, top-sellers table with status, active vs new sellers |
| **5. Finance** | Where does freight hurt, and how do customers pay? | Freight % by order size and category, payment mix, instalments, same-state vs cross-state freight |

| | |
|---|---|
| ![Delivery](images/dashboard_delivery.png) | ![Customers](images/dashboard_customers.png) |
| ![Sellers](images/dashboard_sellers.png) | ![Finance](images/dashboard_finance.png) |

---

## Key Findings

| Area | Finding | So what |
|---|---|---|
| **Growth** | GMV **+138%** year on year (Jan–Aug 2018 vs 2017). Black Friday 2017 was the peak month at about R$ 1.0 M, then sales levelled off at R$ 0.85–0.99 M a month | Strong demand, but growth has stalled since Jan 2018. Southeast customers bring 65% of GMV |
| **Delivery** | 6.8% of orders arrive late. Late orders average **2.27 stars vs 4.29** on time, and the score drops sharply after the first late day | Late delivery is the single biggest driver of poor ratings |
| **Impact** | Lateness causes about **28% of all 1–2 star reviews** (about 3,590 in 20 months) | Halving late deliveries would remove about 1,800 bad reviews |
| **Root cause** | Late orders spend **27.9 days** with the carrier vs 8.0 for on-time ones. Late rates reach 21.5% in Alagoas and about 13% on routes into the Northeast | The carrier leg to the North and Northeast is where time is lost |
| **Retention** | **97%** of customers buy only once. Under 1% of any monthly cohort orders again in a later month | Growth is bought with acquisition, not earned through loyalty |
| **First order** | A late, badly rated first order lowers the repeat rate (2.25% vs about 3.05%) | Real but small: retention needs its own programme, not just better logistics |
| **Sellers** | The top 10% of sellers bring **67%** of GMV. 119 high-volume sellers are at risk (late over 10% or review under 3.8), carrying 17% of GMV | Revenue depends on few sellers, and some of the biggest have poor service |
| **Seller churn** | 1,230 sellers (41%) made no sale in Jun–Aug 2018 while active sellers grew 5x | Constant onboarding hides seller churn |
| **Freight** | Freight adds **48.5%** to orders under R$ 50 vs 6.2% on orders over R$ 500 | Supports a free-shipping threshold or bundling |
| **Payments** | **80.5%** of credit-card value is paid in 2+ instalments | Cash arrives later than revenue is booked |

---

## Recommendations

1. **Make on-time delivery the top operations KPI.** Review carriers on routes into the North and Northeast and add buffer days to estimates in the worst states (Alagoas, Maranhão, Sergipe).
2. **Set a seller dispatch target** (hand to the carrier within 3 days) and coach the 119 at-risk high-volume sellers first.
3. **Launch a second-order programme**, starting with the ~21,000 lapsed high-value customers who hold R$ 5.6 M of past GMV.
4. **Account-manage the top 10% of sellers** and report seller churn next to seller onboarding.
5. **Test a free-shipping threshold** or bundling for orders under R$ 50.
6. **Forecast cash on instalment collections**, not on order dates.

---

## Technical Highlights

**SQL (PostgreSQL)**
- Medallion layers (raw → staging → star schema) with re-runnable scripts and built-in quality checks
- Window functions: `ROW_NUMBER` (review de-duplication, customer order numbering), `LAG` (MoM growth), `SUM() OVER` (running totals, Pareto shares), `RANK`, `NTILE` (RFM, seller deciles)
- Cohort retention matrix, RFM segmentation, seller churn and impact sizing written in plain SQL
- Calendar table generated with `generate_series`

**Power BI / DAX**
- `TREATAS` to filter `fact_orders` from item-level filters (category, seller) without a fact-to-fact relationship
- `KEEPFILTERS` so measure filters intersect with the visual's own filters instead of overwriting them
- Field parameter for the metric switch, what-if parameter for the late-delivery scenario
- Like-for-like YTD growth (`REMOVEFILTERS` + year/month logic) instead of a misleading `SAMEPERIODLASTYEAR` on a partial year
- Dynamic `TOPN` measure for the top-10% seller share
- Sort-by columns built in Power Query to avoid circular dependencies
- Conditional formatting by rules and field values for heatmaps, status labels and risk colours

---

## Repository Structure

```
olist-ecommerce-analytics/
├── data/raw/                       # Kaggle CSVs (not committed, see How to Run)
├── notebooks/
│   └── o_list_EDA.ipynb            # data understanding, quality audit, EDA, load to PostgreSQL
├── sql/
│   ├── 00_create_database.sql
│   ├── 01_staging_clean.sql
│   ├── 02_star_schema.sql
│   ├── 03_business_queries.sql
│   └── 04_powerbi_views.sql
├── powerbi/
│   ├── olist_dashboard.pbix
│   └── dax_measures.dax
├── docs/
│   ├── Business_Problem_Statement.pdf
│   └── Project_Report.pdf
├── images/                         # dashboard screenshots, data model
├── requirements.txt
├── .gitignore
└── README.md
```

---

## How to Run

**Prerequisites:** Python 3.11+, PostgreSQL with pgAdmin, Power BI Desktop, VS Code with the Python and Jupyter extensions.

1. **Get the data.** Download the dataset from [Kaggle](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) and put the CSVs in `data/raw/`.
2. **Set up Python.**
   ```bash
   python -m venv .venv
   .venv\Scripts\activate          # Windows
   pip install -r requirements.txt
   ```
3. **Create the database.** In pgAdmin, open a Query Tool on the `postgres` database and run `sql/00_create_database.sql`.
4. **Run the notebook.** Open `notebooks/o_list_EDA.ipynb`, select the `.venv` kernel, and run all cells. The last section loads the raw CSVs into PostgreSQL as `raw_*` tables. Set your own PostgreSQL password in the connection cell (keep it out of Git).
5. **Build the model.** In pgAdmin, open a Query Tool on `olist_db` and run, in order: `01_staging_clean.sql` → `02_star_schema.sql` → `04_powerbi_views.sql` → `03_business_queries.sql`. The star schema script should end with `gmv_difference = 0.00`.
6. **Open the dashboard.** Open `powerbi/olist_dashboard.pbix`, go to **Transform data → Data source settings**, point it at your PostgreSQL server, and click **Refresh**.

---

## Limitations and Next Steps

**Limitations**
- The data has no costs, commission rates or marketing spend, so profit and acquisition cost cannot be measured.
- The data ends in August 2018: the 2018 cohorts have had little time to repeat.
- Reviews and lateness are linked in observational data. The effect is large and consistent, but this is not a controlled experiment.

**Next steps**
- Add the Olist marketing-funnel dataset to measure seller acquisition (lead → signed seller → first sale)
- Topic analysis of 1–2 star review comments (Portuguese text)
- A late-delivery risk model from route, product weight, seller dispatch history and season

---

## Author

**Shourya Prasad**, Data Analyst
[LinkedIn](https://www.linkedin.com/in/shourya-prasad-b0288b22b/) · [GitHub](https://github.com/shouryapd2002) · shouryaprasad118@gmail.com
