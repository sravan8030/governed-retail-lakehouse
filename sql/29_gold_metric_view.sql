-- 29. Metric view for sales (21 Dec row, D043). Run once, step by step, as a member of retail_data_owners.
-- One governed definition of each D024 measure, defined on the line-level fact so that distinct counts and
-- ratios are computed at whatever grain the question asks, never added up from daily rows.
-- Grants are not made here: the analysts' SELECT is in infra/terraform/grants.tf (AC-10).

-- Step 1. The metric view
CREATE OR REPLACE VIEW retail.gold.sales_metrics
WITH METRICS
LANGUAGE YAML
AS $$
version: 1.1
comment: >-
  Governed sales measures (D024, docs/definitions.md) over gold.fact_sales. Net sales = gross product
  sales + returns + discounts; shipping income is outside net sales. Stock movements are excluded by the
  fact. Owner retail_data_owners; steward retail_data_stewards.
source: retail.gold.fact_sales

joins:
  - name: cal
    source: retail.gold.dim_date
    'on': source.date_key = cal.date_key
  - name: ctry
    source: retail.gold.dim_country
    'on': source.country_code = ctry.country_code

dimensions:
  - name: business_date
    expr: source.business_date
    comment: Calendar date of the invoice line (D018). Not a banking business day.
  - name: month
    expr: CAST(DATE_TRUNC('MONTH', source.business_date) AS DATE)
    comment: First day of the month of the business date.
  - name: year
    expr: cal.year
  - name: is_trading_day
    expr: cal.is_trading_day
    comment: True when the shop was expected to trade (trading calendar, F015).
  - name: country
    expr: source.country
    comment: Transaction country, the country on the invoice line. Not the customer's home country.
    synonyms: [market, region]
  - name: country_code
    expr: source.country_code
  - name: is_domestic
    expr: ctry.is_domestic
    comment: True for the United Kingdom.
  - name: line_type
    expr: source.line_type
    comment: product, discount or postage; other line types are not in this view.
  - name: invoice_type
    expr: source.invoice_type
    comment: sale or cancellation.

measures:
  - name: gross_sales
    expr: SUM(source.gross_sales)
    comment: Line value of product lines on sale invoices, GBP. Free items count as 0.
    synonyms: [gross revenue, gross product sales]
  - name: returns
    expr: SUM(source.returns)
    comment: Line value of product lines on cancellation invoices, GBP. Negative.
  - name: discounts
    expr: SUM(source.discounts)
    comment: Line value of discount lines, GBP. Negative on sales.
  - name: net_sales
    expr: SUM(source.net_sales)
    comment: Gross product sales + returns + discounts, GBP. The headline sales figure (D024).
    synonyms: [revenue, sales, turnover, net revenue]
  - name: shipping_income
    expr: SUM(source.shipping_income)
    comment: Postage and carriage lines, GBP. Revenue, reported apart from net sales.
    synonyms: [postage, carriage]
  - name: units_sold
    expr: SUM(source.units_sold)
  - name: units_returned
    expr: SUM(source.units_returned)
  - name: sale_invoices
    expr: COUNT(DISTINCT source.invoice) FILTER (WHERE source.invoice_type = 'sale')
    comment: Distinct sale invoices. Not additive across days or countries.
    synonyms: [orders, transactions]
  - name: known_customers
    expr: COUNT(DISTINCT source.customer_key) FILTER (WHERE source.invoice_type = 'sale' AND source.has_customer)
    comment: Distinct identified customers with a sale. Lines with no customer are not counted. Not additive.
    synonyms: [customers, buyers]
  - name: return_rate
    expr: -SUM(source.returns) / NULLIF(SUM(source.gross_sales), 0)
    comment: Returns as a share of gross product sales, computed at the grain asked; never an average of daily rates.
  - name: average_invoice_value
    expr: SUM(source.net_sales) / NULLIF(COUNT(DISTINCT source.invoice) FILTER (WHERE source.invoice_type = 'sale'), 0)
    comment: Net sales per sale invoice, GBP. Returns and discounts lower it (definitions.md).
    synonyms: [average order value, AOV]
$$;

-- Changing the definition: rerun step 1 and step 2, then `terraform plan` to confirm the analysts' grant is intact
-- (CREATE OR REPLACE may reset grants; Terraform restores them).

-- Step 2. Owner: the group accountable for the definitions (MD-01 flags a person-owned object)
ALTER VIEW retail.gold.sales_metrics OWNER TO `retail_data_owners`;

-- Step 3. Evidence (run as an all-regions reader). Targets in comments.

-- E1. Same numbers as the certified table, by day: target 0 rows. Result 22 Dec: 0 rows (RC-07)
WITH mv AS (
  SELECT business_date, country, MEASURE(net_sales) AS net_sales, MEASURE(gross_sales) AS gross_sales
  FROM retail.gold.sales_metrics GROUP BY ALL
)
SELECT d.business_date, d.country, d.net_sales, mv.net_sales AS mv_net_sales
FROM retail.gold.daily_sales d
FULL JOIN mv ON mv.business_date = d.business_date AND mv.country = d.country
WHERE d.net_sales IS DISTINCT FROM mv.net_sales OR d.gross_sales IS DISTINCT FROM mv.gross_sales;

-- E2. Why the view is on the line-level fact: customers are not additive.
--     Adding daily_sales.known_customers over a month counts a customer once per day they bought.
--     Result 22 Dec: Dec 2009 952 against 1,353 (+42%) (F060)
SELECT m.month, m.customers_mv, d.customers_summed_from_days
FROM (SELECT month, MEASURE(known_customers) AS customers_mv FROM retail.gold.sales_metrics GROUP BY ALL) m
JOIN (SELECT DATE_TRUNC('MONTH', business_date) AS month, SUM(known_customers) AS customers_summed_from_days
      FROM retail.gold.daily_sales GROUP BY ALL) d ON d.month = m.month
ORDER BY m.month LIMIT 6;

-- E3. Ratio at the grain asked vs average of daily ratios (the classic BI error). Result 22 Dec: 3.65% against 5.09%
SELECT MEASURE(return_rate) AS return_rate_correct,
       (SELECT AVG(-returns / NULLIF(gross_sales, 0)) FROM retail.gold.daily_sales) AS average_of_daily_rates
FROM retail.gold.sales_metrics;

-- E4. The row filter carries through: countries and rows seen through the view match daily_sales for this reader.
--     Result 22 Dec: 43 = 43 as an all-regions reader. As an analyst only, refused (F061: pipeline owner check)
SELECT (SELECT COUNT(DISTINCT country) FROM retail.gold.daily_sales)                      AS countries_table,
       (SELECT COUNT(*) FROM (SELECT country FROM retail.gold.sales_metrics GROUP BY ALL)) AS countries_view;
