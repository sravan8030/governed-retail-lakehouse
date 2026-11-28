-- 13_silver_ref_country.sql
-- Reference table 2 of 4: source country text to a standard code (F022).
-- One row per value exactly as it arrives in the source. The code is authored here, never inferred from the text.
-- Run as a member of retail_all_regions: the row filter on Bronze applies to the reconciliation in step 4.

--Step 1: the table, with constraints that refuse inconsistent rows
CREATE TABLE IF NOT EXISTS retail.silver.ref_country (
  source_country STRING  NOT NULL COMMENT 'Country value exactly as received in bronze.transactions, including case and spacing',
  country_code   STRING  NOT NULL COMMENT 'ISO 3166-1 alpha-2 code; EU for European Community; user-assigned XC, XW for regions; ZZ for unknown. Never NULL, so completeness reports can count unknowns',
  country_name   STRING  NOT NULL COMMENT 'Standard English short name',
  code_type      STRING  NOT NULL COMMENT 'iso_3166_1 | iso_reserved | user_assigned | unknown',
  is_iso_3166    BOOLEAN NOT NULL COMMENT 'True if the code is an ISO 3166-1 country or territory (e.g. HK, BM are territories). False for regions, trading blocs and unknown',
  is_domestic    BOOLEAN NOT NULL COMMENT 'True for the United Kingdom, the retailer\'s home market',
  mapping_note   STRING           COMMENT 'Why a non-obvious mapping was chosen, and any assumption pending business confirmation',
  source         STRING           COMMENT 'ISO 3166-1, or assumption pending confirmation',
  CONSTRAINT pk_ref_country PRIMARY KEY (source_country)
) COMMENT 'Maps each source country value to a standard code and flags values that are not countries (F022). Any value missing from this table is quarantined in Silver as unknown_country, so the table must be kept current. Owned by retail_data_stewards';

-- Enforced. Comment out the two ADD CONSTRAINT lines after the first run (they fail if the constraint exists)
ALTER TABLE retail.silver.ref_country ADD CONSTRAINT valid_code
  CHECK (country_code RLIKE '^[A-Z]{2}$');
ALTER TABLE retail.silver.ref_country ADD CONSTRAINT type_matches_flag
  CHECK (code_type IN ('iso_3166_1', 'iso_reserved', 'user_assigned', 'unknown')
         AND is_iso_3166 = (code_type = 'iso_3166_1'));

--Step 2: load. 43 source values, 1,067,371 rows (P10)
INSERT OVERWRITE retail.silver.ref_country
  (source_country, country_code, country_name, code_type, is_iso_3166, is_domestic, mapping_note, source)
SELECT source_country, country_code, country_name, code_type,
       code_type = 'iso_3166_1'    AS is_iso_3166,
       country_code = 'GB'         AS is_domestic,
       mapping_note,
       CASE WHEN mapping_note IS NULL OR code_type = 'iso_3166_1' AND mapping_note NOT LIKE '%Assumption%'
            THEN 'ISO 3166-1' ELSE 'Assumption pending business confirmation' END AS source
FROM VALUES
  ('United Kingdom',       'GB', 'United Kingdom',         'iso_3166_1',    NULL),
  ('EIRE',                 'IE', 'Ireland',                'iso_3166_1',    'Irish-language name in the source; ISO short name is Ireland'),
  ('Germany',              'DE', 'Germany',                'iso_3166_1',    NULL),
  ('France',               'FR', 'France',                 'iso_3166_1',    NULL),
  ('Netherlands',          'NL', 'Netherlands',            'iso_3166_1',    NULL),
  ('Spain',                'ES', 'Spain',                  'iso_3166_1',    NULL),
  ('Switzerland',          'CH', 'Switzerland',            'iso_3166_1',    NULL),
  ('Belgium',              'BE', 'Belgium',                'iso_3166_1',    NULL),
  ('Portugal',             'PT', 'Portugal',               'iso_3166_1',    NULL),
  ('Australia',            'AU', 'Australia',              'iso_3166_1',    NULL),
  ('Channel Islands',      'XC', 'Channel Islands',        'user_assigned', 'Not one country: Jersey (JE) and Guernsey (GG) are separate in ISO 3166. Kept as a region until the source can tell them apart (F022 open question)'),
  ('Italy',                'IT', 'Italy',                  'iso_3166_1',    NULL),
  ('Norway',               'NO', 'Norway',                 'iso_3166_1',    NULL),
  ('Sweden',               'SE', 'Sweden',                 'iso_3166_1',    NULL),
  ('Cyprus',               'CY', 'Cyprus',                 'iso_3166_1',    NULL),
  ('Finland',              'FI', 'Finland',                'iso_3166_1',    NULL),
  ('Austria',              'AT', 'Austria',                'iso_3166_1',    NULL),
  ('Denmark',              'DK', 'Denmark',                'iso_3166_1',    NULL),
  ('Unspecified',          'ZZ', 'Unknown',                'unknown',       'Placeholder for a missing value; a NULL or blank check cannot see it (F022)'),
  ('Greece',               'GR', 'Greece',                 'iso_3166_1',    NULL),
  ('Japan',                'JP', 'Japan',                  'iso_3166_1',    NULL),
  ('Poland',               'PL', 'Poland',                 'iso_3166_1',    NULL),
  ('USA',                  'US', 'United States',          'iso_3166_1',    'Abbreviation in the source'),
  ('United Arab Emirates', 'AE', 'United Arab Emirates',   'iso_3166_1',    NULL),
  ('Israel',               'IL', 'Israel',                 'iso_3166_1',    NULL),
  ('Hong Kong',            'HK', 'Hong Kong',              'iso_3166_1',    'ISO 3166-1 territory, not a sovereign country'),
  ('Singapore',            'SG', 'Singapore',              'iso_3166_1',    NULL),
  ('Malta',                'MT', 'Malta',                  'iso_3166_1',    NULL),
  ('Iceland',              'IS', 'Iceland',                'iso_3166_1',    NULL),
  ('Canada',               'CA', 'Canada',                 'iso_3166_1',    NULL),
  ('Lithuania',            'LT', 'Lithuania',              'iso_3166_1',    NULL),
  ('RSA',                  'ZA', 'South Africa',           'iso_3166_1',    'Abbreviation in the source (Republic of South Africa)'),
  ('Bahrain',              'BH', 'Bahrain',                'iso_3166_1',    NULL),
  ('Brazil',               'BR', 'Brazil',                 'iso_3166_1',    NULL),
  ('Thailand',             'TH', 'Thailand',               'iso_3166_1',    NULL),
  ('Korea',                'KR', 'South Korea',            'iso_3166_1',    'Assumption: South Korea (Republic of Korea). The source does not say which Korea (F022)'),
  ('European Community',   'EU', 'European Union',         'iso_reserved',  'A trading bloc, not a country; name obsolete since 2009. EU is exceptionally reserved in ISO 3166-1, not a country code'),
  ('Lebanon',              'LB', 'Lebanon',                'iso_3166_1',    NULL),
  ('West Indies',          'XW', 'West Indies',            'user_assigned', 'A region of many countries; no ISO code. Kept as a region'),
  ('Bermuda',              'BM', 'Bermuda',                'iso_3166_1',    'ISO 3166-1 territory, not a sovereign country'),
  ('Nigeria',              'NG', 'Nigeria',                'iso_3166_1',    NULL),
  ('Czech Republic',       'CZ', 'Czechia',                'iso_3166_1',    'Former short name; ISO short name is Czechia since 2016'),
  ('Saudi Arabia',         'SA', 'Saudi Arabia',           'iso_3166_1',    NULL)
AS t(source_country, country_code, country_name, code_type, mapping_note);

--Step 3: ownership and business accountability (D013)
ALTER TABLE retail.silver.ref_country OWNER TO `retail_data_stewards`;
ALTER TABLE retail.silver.ref_country
  SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

--Step 4: evidence
-- 4a. Shape. Expect 43 values: 39 iso_3166_1, 1 iso_reserved (EU), 2 user_assigned (XC, XW), 1 unknown (ZZ); 1 domestic
SELECT code_type, is_iso_3166, COUNT(*) AS values_mapped, COUNT_IF(is_domestic) AS domestic
FROM retail.silver.ref_country
GROUP BY ALL
ORDER BY values_mapped DESC;

-- 4b. Completeness: every Bronze value is in the table (target: 0 rows)
SELECT b.country, COUNT(*) AS total_rows
FROM retail.bronze.transactions b
LEFT ANTI JOIN retail.silver.ref_country r ON r.source_country = b.country
GROUP BY b.country;

-- 4c. Conservation: the join neither loses nor duplicates rows. Expect 1,067,371 on both sides
SELECT (SELECT COUNT(*) FROM retail.bronze.transactions)                    AS bronze_rows,
       (SELECT COUNT(*) FROM retail.bronze.transactions b
        JOIN retail.silver.ref_country r ON r.source_country = b.country)    AS mapped_rows;

-- 4d. Rows by code type: how much of the data has no usable country. Expect unknown 756; user_assigned 1,718; iso_reserved 61
SELECT r.code_type, COUNT(*) AS total_rows,
       ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct_rows
FROM retail.bronze.transactions b
JOIN retail.silver.ref_country r ON r.source_country = b.country
GROUP BY r.code_type
ORDER BY total_rows DESC;

-- 4e. Ownership and tags
SELECT table_name, table_owner FROM retail.information_schema.tables WHERE table_schema = 'silver';
SELECT table_name, tag_name, tag_value FROM retail.information_schema.table_tags WHERE schema_name = 'silver';

--Step 5: negative test, run once, then comment out.
-- Expect an error: CHECK constraint valid_code violated (three-letter, lower-case code)
-- INSERT INTO retail.silver.ref_country (source_country, country_code, country_name, code_type, is_iso_3166, is_domestic)
-- VALUES ('Test', 'gbr', 'Test', 'iso_3166_1', true, false);

-- Then rerun CTL_TAG_VOCABULARY and CTL_OWNERSHIP_NO_PERSON: expect 0 rows each
