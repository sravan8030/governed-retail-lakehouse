# Business definitions and critical data elements

Status: **reviewed 2026-11-11**. Definitions are taken from profiling evidence (`docs/findings.md`). Items marked *Open* need a business owner's decision before Gold; until then Gold reports them separately rather than guessing.

## 1. Business terms

| Term | Definition | Derived from | Evidence |
| --- | --- | --- | --- |
| Invoice | One customer transaction, identified by a 6-digit number. A prefix of `C` marks a cancellation; `A` marks a bad-debt adjustment | `invoice` | F011 |
| Invoice line | One row of an invoice: one stock code, a quantity and a unit price. The Silver grain is one invoice line after exact duplicates are removed | Source row | F008 |
| Line type | What an invoice line represents: `product`, `postage`, `fee`, `discount`, `manual`, `adjustment` (financial, with a price), `bad_debt`, `sample`, `voucher`, `test` or `stock_movement`. Codes outside the standard product scheme are classified only by the stock-code reference list; codes in the standard scheme (`^[0-9]{5}[A-Z]{0,2}$` after `upper(trim())`) are products by rule; any other code is quarantined. `stock_movement` is derived from the row, not the code (D020, D023) | `stock_code` + reference list | F012, F013, F016, F019, F020 |
| Product sale | An invoice line with line type `product` on a normal (not `C`, not `A`) invoice, with quantity > 0 and price > 0 | Derived | F009, F010 |
| Cancellation | An invoice line on a `C` invoice. Quantity is negative. It reverses all or part of an earlier sale | `invoice`, `quantity` | F009, F011, F013 |
| Free item | A product line with price 0 on a normal invoice, with a customer. Counts as units shipped, not as revenue (D023) | `price`, `customer_id` | F010 |
| Stock movement | A line on a normal invoice with price 0 and no customer, of either sign: a stock change, not a customer transaction. Negative = out (write-off: damage, loss, transfer); positive = in (found, counted, received). Reason code from the stock-movement reason table; no description gives `not_given`, unlisted text (including a bare product name) gives `unmapped`. Excluded from sales metrics in both directions (D021, D023) | Derived | F007, F013, F021 |
| Line value | `quantity × price`, in GBP. Negative on cancellations | Derived | |
| Gross product sales | Line value of product lines on sale invoices. Stock movements excluded; free items count as 0 (D024) | Derived | |
| Returns | Line value of product lines on cancellation invoices (negative) (D024) | Derived | |
| Discounts | Line value of discount (`D`) lines, on any invoice type (negative on sales, positive on their cancellations) (D024) | Derived | |
| Net sales | Gross product sales + returns + discounts. The headline sales figure (D024) | Derived | |
| Shipping income | Line value of postage and carriage lines. Revenue, reported separately from net sales (D024) | Derived | |
| Return rate | Returns as a share of gross product sales, sign removed: `-returns / gross product sales`, computed over the period and markets asked, never as an average of daily rates (D043) | Derived | F060 |
| Average invoice value | Net sales per sale invoice (distinct invoices on normal sale invoices). Returns and discounts in the period lower it, so it shows what the business kept per order, not what customers first ordered (D043) | Derived | |
| Other lines | Fees, bad debt, financial adjustments, manual, samples and vouchers: reported in their own measures, never in sales. Manual lines are pending a business definition (D024) | Derived | F016 |
| Customer | A business customer identified by a 5-digit `customer_id`. Lines with no ID are kept and flagged; they are not one "unknown customer" | `customer_id` | F006 |
| Transaction country | The country recorded on the invoice line. The only country used for geographic reporting | `country` + country reference table | F022, F023 |
| Customer country | The transaction country on the customer's most recent invoice. Descriptive only | Derived | F023 *Open:* 13 conflicting IDs |
| Trading day | A day on which the business is expected to trade: not a Saturday, not a UK bank holiday, not within the Christmas shutdown (24–31 Dec). Loaded from the trading calendar, not calculated | Trading calendar | F015 |
| Business date | The calendar date a line belongs to: the date part of the invoice date and time. Every line has one, whether or not the shop was trading that day. Not the banking sense of "business day" (a Monday to Friday settlement day): this retailer trades on Sundays and is closed on Saturdays, so open days are called trading days | `invoice_date` | D018 |
| Product description | The single description chosen for a stock code: the most frequent cleaned description on its product sales | Derived | F014, F024 |

## 2. Critical data elements

A field is critical if an error in it changes revenue, customer counts or a regulatory-style report. `description` is not critical: it is a label, and an error in it doesn't change any number.

| CDE | Source column | Silver type | Why critical | Rules (planned) | Findings |
| --- | --- | --- | --- | --- | --- |
| Invoice number | `invoice` | STRING | Drives invoice type (sale, cancellation, bad debt) and order counts | Not null; matches `^[CA]?[0-9]{6}$`; unknown prefix → quarantine | F011 |
| Stock code | `stock_code` | STRING | Drives line type, so decides what counts as a product sale | Not null; trimmed; found in stock-code reference list, else quarantine | F012, F019, F020 |
| Quantity | `quantity` | INT | Every unit and value measure | Is integer; not 0 (none found, so any zero is new); sign consistent with invoice type and line type | F009, F013 |
| Unit price | `price` | DECIMAL(12,4) | Every value measure | Is numeric; ≥ 0 except bad-debt lines; 0 allowed only as free item or non-sale line | F010, F018 |
| Invoice date | `invoice_date` | TIMESTAMP | Period reporting, freshness | Parses as `yyyy-MM-dd HH:mm:ss`; within the expected range; assumed UK local time | F015 |
| Customer ID | `customer_id` | STRING | Customer counts, retention, customer value | 5 digits when present; missing allowed and flagged `has_customer = false` | F006, F023 |
| Country | `country` | STRING (ISO 3166 alpha-2) | Geographic revenue | Mapped through the country reference table; unmapped → quarantine | F022, F023 |
| Line type | Derived | STRING | Separates revenue from postage, fees and adjustments | Every line gets exactly one value from the allowed list | F016 |
| Line value | Derived | DECIMAL(18,4) | Every revenue figure | Equals `quantity × price`; reconciles to Bronze totals | |

## 3. Reference data needed

| Reference table | Content | Why it can't be a rule in code | Findings |
| --- | --- | --- | --- |
| Stock-code classification | Codes outside the standard product scheme and their line type: `retail.silver.ref_stock_code` | Products and non-products share code patterns and lengths | F012, F016, P11 |
| Country | Source value → ISO code, region flag: `retail.silver.ref_country` | Free-text values, placeholders, regions | F022 |
| Trading calendar | Non-trading days: `retail.silver.ref_trading_calendar` | One-off and substitute holidays can't be calculated | F015 |
| Stock-movement reason | Free-text reason → controlled reason code: `retail.silver.ref_stock_movement_reason` (renamed from `ref_writeoff_reason`, D023) | Reasons typed with inconsistent spelling | F021 |

## 4. Open questions for the business owner

1. ~~Do discount lines reduce net product sales?~~ Yes: inside net sales (D024).
2. ~~Is postage revenue?~~ Yes, as shipping income, outside net sales (D024).
6. What are `manual` lines (1,392 in Silver, net −£83,311)? Price corrections that belong in sales, or something else? Excluded from sales until answered (D024).
3. For the 13 customers with two countries: one customer with several sites, or several customers sharing an ID? (F023)
4. Is the Christmas shutdown (24–31 Dec) a standing rule? (F015)
5. Should test records (TEST001, TEST002) be removed at source? (F019)

## 5. Classification tags

Tags are labels stored in Unity Catalog. Databricks gives them no meaning; the meaning is defined here, and the controls listed below check that it is followed. Only the keys and values in this table may be used.

| Tag key | Allowed values | Meaning | Applied to |
| --- | --- | --- | --- |
| `cde` | `true` | A critical data element (section 2) | `invoice`, `stock_code`, `quantity`, `price`, `invoice_date`, `customer_id`, `country` |
| `pii` | `direct_id` | Identifies a person on its own (e.g. name, email) | None in this dataset |
| `pii` | `pseudonymous_id` | Identifies a person or business only through a lookup | `customer_id` |
| `pii` | `quasi_id` | Could identify someone in combination with other columns | None tagged yet |
| `data_owner` | An account group name | The group accountable for the data (DAMA data owner); business ownership, separate from the Unity Catalog `OWNER` | Catalog `retail`: `retail_data_owners` |
| `data_steward` | An account group name | The group responsible for definitions, rules and quality | Catalog `retail`: `retail_data_stewards` |

**Rules**

1. Any column tagged `pii`, whatever its value, must be masked, either by a per-column mask or by an ABAC column-mask policy that matches its tag value and exempts `pii_readers`. A tag alone does not protect anything. `pii` is a governed tag: Databricks refuses values outside the three allowed. Checked by PII coverage control v2 in `sql/11_governed_value_tags_ABAC.sql` (expected result: 0 rows).
2. Unmasked access to `pii` columns is granted only through membership of the account group `pii_readers` (D011).
3. Tag keys and values are lower case and must come from the table above. A tag outside this list is an exception to be corrected.

Pseudonymous IDs are masked by the ABAC policy `mask_pii_pseudonymous` on schema `retail.bronze` (D017). Values without a policy (`direct_id`, `quasi_id`) need one before they are used.
