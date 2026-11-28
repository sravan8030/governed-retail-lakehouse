-- 14_silver_ref_stock_code.sql
-- Reference table 3 of 4: stock codes outside the standard product scheme, and their line type (F012, F016, F019, F020).
-- How Silver will classify a line (D020, proposed):
--   1. Normalise the code: upper(trim(stock_code)) (F020: 'm' = 'M', '47503J ' = '47503J')
--   2. If the normalised code is in this table, use its line_type
--   3. Else, if it matches the standard product scheme ^[0-9]{5}[A-Z]{0,2}$, line_type = product
--   4. Else quarantine as unknown_stock_code, for a steward to classify and add here
-- Stock adjustments (F013) are derived from the row (normal invoice, quantity < 0, price 0, no customer), not from the code.
-- Run as a member of retail_all_regions: the row filter on Bronze applies to step 4.

--Step 1: the table
CREATE TABLE IF NOT EXISTS retail.silver.ref_stock_code (
  stock_code         STRING  NOT NULL COMMENT 'Normalised code: upper case, no leading or trailing spaces. Silver matches upper(trim(stock_code)) to this',
  line_type          STRING  NOT NULL COMMENT 'product | postage | fee | discount | manual | adjustment | bad_debt | sample | voucher | test (definitions.md section 1)',
  sample_description STRING           COMMENT 'Description seen in the source, for reviewers. Not authoritative',
  needs_review       BOOLEAN NOT NULL COMMENT 'True when the line type is inferred (no description, or by analogy) and a business owner should confirm',
  mapping_note       STRING           COMMENT 'Why this line type was chosen',
  CONSTRAINT pk_ref_stock_code PRIMARY KEY (stock_code)
) COMMENT 'Stock codes outside the standard 5-digit product scheme, with their line type. Codes in the standard scheme are products by rule; any other code not listed here is quarantined. Owned by retail_data_stewards';

-- Enforced. Comment out after the first run
ALTER TABLE retail.silver.ref_stock_code ADD CONSTRAINT valid_line_type
  CHECK (line_type IN ('product', 'postage', 'fee', 'discount', 'manual', 'adjustment', 'bad_debt', 'sample', 'voucher', 'test'));
ALTER TABLE retail.silver.ref_stock_code ADD CONSTRAINT normalised_code
  CHECK (stock_code = upper(trim(stock_code)));

--Step 2: load. 63 source codes become 61 after normalising: 'm' joins 'M'; '47503J ' becomes a standard product code and needs no row
INSERT OVERWRITE retail.silver.ref_stock_code
  (stock_code, line_type, sample_description, needs_review, mapping_note)
SELECT * FROM VALUES
  -- Postage and carriage
  ('POST',         'postage',    'POSTAGE',                         false, NULL),
  ('DOT',          'postage',    'DOTCOM POSTAGE',                  false, NULL),
  ('C2',           'postage',    'CARRIAGE',                        false, NULL),
  ('C3',           'postage',    NULL,                              true,  'No description, 1 row. Assumed carriage by analogy with C2'),
  -- Fees and charges (not revenue from goods)
  ('BANK CHARGES', 'fee',        'Bank Charges',                    false, NULL),
  ('AMAZONFEE',    'fee',        'AMAZON FEE',                      false, 'Marketplace fee'),
  ('CRUK',         'fee',        'CRUK Commission',                 false, 'Commission to Cancer Research UK'),
  -- Discounts, manual entries, adjustments, bad debt
  ('D',            'discount',   'Discount',                        false, NULL),
  ('M',            'manual',     'Manual',                          false, 'Also arrives as lower-case m (F020)'),
  ('ADJUST',       'adjustment', 'Adjustment by Peter on 24/05/2010', false, 'Financial adjustment with a price. Not a stock adjustment (F013), which is derived from the row'),
  ('ADJUST2',      'adjustment', 'Adjustment by Peter on Jun 25 2010', false, 'As ADJUST'),
  ('B',            'bad_debt',   'Adjust bad debt',                 false, NULL),
  -- Samples, vouchers, test records
  ('S',            'sample',     'SAMPLES',                         false, NULL),
  ('GIFT_0001_10', 'voucher',    'Dotcomgiftshop Gift Voucher £10.00', false, NULL),
  ('GIFT_0001_20', 'voucher',    'Dotcomgiftshop Gift Voucher £20.00', false, NULL),
  ('GIFT_0001_30', 'voucher',    'Dotcomgiftshop Gift Voucher £30.00', false, NULL),
  ('GIFT_0001_40', 'voucher',    'Dotcomgiftshop Gift Voucher £40.00', false, NULL),
  ('GIFT_0001_50', 'voucher',    'Dotcomgiftshop Gift Voucher £50.00', false, NULL),
  ('GIFT_0001_60', 'voucher',    NULL,                              true,  'No description. Assumed by the code pattern of the other vouchers'),
  ('GIFT_0001_70', 'voucher',    'Dotcomgiftshop Gift Voucher £70.00', false, NULL),
  ('GIFT_0001_80', 'voucher',    'Dotcomgiftshop Gift Voucher £80.00', false, NULL),
  ('GIFT_0001_90', 'voucher',    NULL,                              true,  'No description. Assumed by the code pattern of the other vouchers'),
  ('GIFT',         'voucher',    NULL,                              true,  'No description, 1 row. Assumed voucher'),
  ('TEST001',      'test',       'This is a test product.',         false, 'Quarantine as test_record (F019)'),
  ('TEST002',      'test',       'This is a test product.',         false, 'Quarantine as test_record (F019)'),
  -- Genuine products on a different code scheme (online gift shop and others)
  ('PADS',         'product',    'PADS TO MATCH ALL CUSHIONS',      false, NULL),
  ('SP1002',       'product',    'KID\'S CHALKBOARD/EASEL',         false, NULL),
  ('DCGSSGIRL',    'product',    'GIRLS PARTY BAG',                 false, NULL),
  ('DCGSSBOY',     'product',    'BOYS PARTY BAG',                  false, NULL),
  ('DCGSLGIRL',    'product',    NULL,                              true,  'No description. Assumed party bag by analogy with DCGSSGIRL'),
  ('DCGSLBOY',     'product',    NULL,                              true,  'No description. Assumed party bag by analogy with DCGSSBOY'),
  ('DCGS0003',     'product',    'BOXED GLASS ASHTRAY',             false, NULL),
  ('DCGS0004',     'product',    'HAYNES CAMPER SHOULDER BAG',      false, NULL),
  ('DCGS0006',     'product',    NULL,                              true,  'No description. Assumed product: DCGS codes are the online gift shop range'),
  ('DCGS0016',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0027',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0036',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0037',     'product',    'KEY-RING CORKSCREW',              false, NULL),
  ('DCGS0039',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0041',     'product',    'HAYNES MINI-COOPER PLAYING CARDS', false, NULL),
  ('DCGS0044',     'product',    'HANDZ-OFF CAR FRESHENER',         false, NULL),
  ('DCGS0053',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0055',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0056',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0057',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0058',     'product',    'MISO PRETTY  GUM',                false, NULL),
  ('DCGS0059',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0060',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0062',     'product',    'ROAD-RAGE CAR FRESHENER',         false, NULL),
  ('DCGS0066N',    'product',    'NAVY CUDDLES DOG HOODIE',         false, NULL),
  ('DCGS0066P',    'product',    NULL,                              true,  'No description. Assumed colour variant of DCGS0066N'),
  ('DCGS0067',     'product',    'ebay',                            false, 'Only line is a stock adjustment noted "ebay" (F021); the code is still a product'),
  ('DCGS0068',     'product',    'DOGS NIGHT COLLAR',               false, NULL),
  ('DCGS0069',     'product',    'OOH LA LA DOGS COLLAR',           false, NULL),
  ('DCGS0070',     'product',    'CAMOUFLAGE DOG COLLAR',           false, NULL),
  ('DCGS0071',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0072',     'product',    'CAT CAMOUFLAGUE COLLAR',          false, NULL),
  ('DCGS0073',     'product',    'ebay',                            false, 'As DCGS0067'),
  ('DCGS0074',     'product',    NULL,                              true,  'As DCGS0006'),
  ('DCGS0075',     'product',    'CAMOUFLAGUE DOG LEAD',            false, NULL),
  ('DCGS0076',     'product',    'SUNJAR LED NIGHT NIGHT LIGHT',    false, NULL)
AS t(stock_code, line_type, sample_description, needs_review, mapping_note);
/**
SELECT stock_code, sample_description
FROM retail.silver.ref_stock_code
WHERE stock_code = 'SP1002';
**/ 
--Step 3: ownership and business accountability (D013)
ALTER TABLE retail.silver.ref_stock_code OWNER TO `retail_data_stewards`;
ALTER TABLE retail.silver.ref_stock_code
  SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

--Step 4: evidence
-- 4a. Shape: 61 codes by line type, and how many need review. Expect 61 codes, 20 needing review
SELECT line_type, COUNT(*) AS codes, COUNT_IF(needs_review) AS needs_review
FROM retail.silver.ref_stock_code
GROUP BY ALL
ORDER BY codes DESC;

-- 4b. Completeness: every Bronze line is classified by the table or the product rule (target: 0 rows)
SELECT b.stock_code, COUNT(*) AS total_rows
FROM retail.bronze.transactions b
LEFT ANTI JOIN retail.silver.ref_stock_code r ON r.stock_code = upper(trim(b.stock_code))
WHERE NOT upper(trim(b.stock_code)) RLIKE '^[0-9]{5}[A-Z]{0,2}$'
GROUP BY b.stock_code;

-- 4c. No overlap: no listed code also matches the product rule, so the order of steps 2 and 3 can't matter (target: 0 rows)
SELECT stock_code FROM retail.silver.ref_stock_code
WHERE stock_code RLIKE '^[0-9]{5}[A-Z]{0,2}$';

-- 4d. Rows by line type, with conservation. Expect: product 1,061,458; postage 3,851; manual 1,426; discount 177;
-- fee 161; sample 104; voucher 101; adjustment 70; test 17; bad_debt 6; no unknown; all_rows 1,067,371
WITH classified AS (
  SELECT coalesce(r.line_type,
                  CASE WHEN upper(trim(b.stock_code)) RLIKE '^[0-9]{5}[A-Z]{0,2}$' THEN 'product' END,
                  'unknown') AS line_type
  FROM retail.bronze.transactions b
  LEFT JOIN retail.silver.ref_stock_code r ON r.stock_code = upper(trim(b.stock_code))
)
SELECT line_type, COUNT(*) AS total_rows,
       SUM(COUNT(*)) OVER () AS all_rows
FROM classified
GROUP BY line_type
ORDER BY total_rows DESC;

-- 4e. Ownership and tags
SELECT table_name, table_owner FROM retail.information_schema.tables WHERE table_schema = 'silver';
SELECT table_name, tag_name, tag_value FROM retail.information_schema.table_tags WHERE schema_name = 'silver';

--Step 5: negative tests, run once, then comment out
-- Expect: CHECK constraint normalised_code violated (lower case, trailing space)
-- INSERT INTO retail.silver.ref_stock_code (stock_code, line_type, needs_review) VALUES ('post ', 'postage', false);
-- Expect: CHECK constraint valid_line_type violated (not an allowed line type)
-- INSERT INTO retail.silver.ref_stock_code (stock_code, line_type, needs_review) VALUES ('XTEST', 'commission', false);

-- Then rerun CTL_TAG_VOCABULARY and CTL_OWNERSHIP_NO_PERSON: expect 0 rows each
