-- 15_silver_ref_writeoff_reason.sql
-- Reference table 4 of 4: free-text write-off reasons to a controlled reason code (F021).
-- Applies to stock adjustment lines only (F013): normal invoice, quantity < 0, price 0, no customer.
-- How Silver will assign the reason code:
--   1. Normalise the text: lower(trim(description))
--   2. If it is in this table, use its reason_code
--   3. If the description is NULL, reason_code = not_given (2,689 lines, F013)
--   4. Otherwise reason_code = unmapped: kept in Silver with a warning, and listed for a steward to add here.
--      Not quarantined: a valid write-off should not be held back because of new wording.
-- not_given, unmapped and unknown are all reported as a control gap: a write-off without a reason would fail audit (F021).
-- The 207 mappings were drafted with keyword rules and then reviewed line by line. Rows with is_tentative = true need business confirmation.
-- Run as a member of retail_all_regions: the row filter on Bronze applies to step 4.

--Step 1: the table
CREATE TABLE IF NOT EXISTS retail.silver.ref_writeoff_reason (
  reason_text  STRING  NOT NULL COMMENT 'Normalised description from a stock adjustment line: lower case, no leading or trailing spaces',
  reason_code  STRING  NOT NULL COMMENT 'damage | loss | count_correction | coding_error | entry_correction | channel_transfer | internal_use | donation | unknown',
  is_tentative BOOLEAN NOT NULL COMMENT 'True when the text is uncertain (question marks), names two reasons, or the code is inferred. Business owner to confirm',
  mapping_note STRING           COMMENT 'Why this code was chosen, where not obvious',
  CONSTRAINT pk_ref_writeoff_reason PRIMARY KEY (reason_text)
) COMMENT 'Maps free-text write-off reasons on stock adjustment lines to a controlled reason code (F021). Text not found here is kept in Silver as unmapped and reported for review. Owned by retail_data_stewards';

-- Enforced. Comment out after the first run
ALTER TABLE retail.silver.ref_writeoff_reason ADD CONSTRAINT valid_reason_code
  CHECK (reason_code IN ('damage', 'loss', 'count_correction', 'coding_error', 'entry_correction',
                         'channel_transfer', 'internal_use', 'donation', 'unknown'));
ALTER TABLE retail.silver.ref_writeoff_reason ADD CONSTRAINT normalised_text
  CHECK (reason_text = lower(trim(reason_text)));

--Step 2: load. 207 distinct texts covering 768 lines.
-- Apostrophes are escaped as \' : in Databricks SQL, 'can''t' is read as two adjacent strings and joined to cant (F029)
INSERT OVERWRITE retail.silver.ref_writeoff_reason (reason_text, reason_code, is_tentative, mapping_note)
SELECT * FROM VALUES
  ('check'                              , 'count_correction'  , false, 'Stock check result'),
  ('damaged'                            , 'damage'            , false, NULL),
  ('damages'                            , 'damage'            , false, NULL),
  ('?'                                  , 'unknown'           , false, 'No reason given'),
  ('missing'                            , 'loss'              , false, NULL),
  ('sold as set on dotcom'              , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('dotcom'                             , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('unsaleable, destroyed.'             , 'damage'            , false, NULL),
  ('thrown away'                        , 'damage'            , false, NULL),
  ('smashed'                            , 'damage'            , false, NULL),
  ('given away'                         , 'donation'          , true , 'Assumed a giveaway or donation'),
  ('??'                                 , 'unknown'           , false, 'No reason given'),
  ('damages?'                           , 'damage'            , true , NULL),
  ('crushed'                            , 'damage'            , false, NULL),
  ('dotcom sales'                       , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('mia'                                , 'loss'              , false, 'Missing in action'),
  ('counted'                            , 'count_correction'  , false, NULL),
  ('wet damaged'                        , 'damage'            , false, NULL),
  ('ebay'                               , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('checked'                            , 'count_correction'  , false, NULL),
  ('ebay sales'                         , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('printing smudges/thrown away'       , 'damage'            , false, NULL),
  ('wet pallet'                         , 'damage'            , false, NULL),
  ('broken'                             , 'damage'            , false, NULL),
  ('incorrect stock entry.'             , 'entry_correction'  , false, NULL),
  ('no stock'                           , 'count_correction'  , false, NULL),
  ('rusty throw away'                   , 'damage'            , false, NULL),
  ('display'                            , 'internal_use'      , false, 'Used for display or showroom'),
  ('mouldy'                             , 'damage'            , false, NULL),
  ('missing?'                           , 'loss'              , true , NULL),
  ('lost'                               , 'loss'              , false, NULL),
  ('?missing'                           , 'loss'              , true , NULL),
  ('wet/rusty'                          , 'damage'            , false, NULL),
  ('stock check'                        , 'count_correction'  , false, NULL),
  ('reverse 21/5/10 adjustment'         , 'entry_correction'  , false, NULL),
  ('water damaged'                      , 'damage'            , false, NULL),
  ('wet rusty'                          , 'damage'            , false, NULL),
  ('???missing'                         , 'loss'              , true , NULL),
  ('sold as 1'                          , 'channel_transfer'  , true , 'Assumed sold singly from a set'),
  ('damages wax'                        , 'damage'            , false, NULL),
  ('adjustment'                         , 'entry_correction'  , false, NULL),
  ('mixed up'                           , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('faulty'                             , 'damage'            , false, NULL),
  ('wrong code'                         , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('lost in space'                      , 'loss'              , false, NULL),
  ('wet'                                , 'damage'            , false, NULL),
  ('gone'                               , 'loss'              , false, NULL),
  ('broken zips'                        , 'damage'            , false, NULL),
  ('donated to the food chain charity'  , 'donation'          , false, NULL),
  ('sold as 17003?'                     , 'coding_error'      , true , 'Sold under another code'),
  ('discoloured'                        , 'damage'            , false, NULL),
  ('damages, lost bits etc'             , 'damage'            , true , 'Damage with missing parts'),
  ('amazon sold sets'                   , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('?sold as sets?'                     , 'channel_transfer'  , true , 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('throw away'                         , 'damage'            , false, NULL),
  ('samples'                            , 'internal_use'      , false, NULL),
  ('mix up with c'                      , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('temp adjustment'                    , 'entry_correction'  , false, NULL),
  ('wet pallet-thrown away'             , 'damage'            , false, NULL),
  ('wrongly coded 20713'                , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('wrongly sold sets'                  , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('wrong barcode (22467)'              , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('?lost'                              , 'loss'              , true , NULL),
  ('sold as set on dotcom and amazon'   , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('code mix up? 84930'                 , 'coding_error'      , true , 'Stock booked under the wrong code'),
  ('rusty thrown away'                  , 'damage'            , false, NULL),
  ('lost??'                             , 'loss'              , true , NULL),
  ('mouldy, thrown away.'               , 'damage'            , false, NULL),
  ('re dotcom quick fix.'               , 'entry_correction'  , true , NULL),
  ('dotcom sold in 6\'s'                , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('20713 wrongly marked'               , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('???lost'                            , 'loss'              , true , NULL),
  ('merchant chandler credit error, sto', 'entry_correction'  , false, NULL),
  ('reverse previous adjustment'        , 'entry_correction'  , false, NULL),
  ('taig adjust no stock'               , 'count_correction'  , false, NULL),
  ('wet?'                               , 'damage'            , true , NULL),
  ('dotcom sold sets'                   , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('damages/display'                    , 'damage'            , true , 'Two reasons: damage and display'),
  ('mystery! only ever imported 1800'   , 'count_correction'  , true , NULL),
  ('mouldy, unsaleable.'                , 'damage'            , false, NULL),
  ('????damages????'                    , 'damage'            , true , NULL),
  ('thrown away-can\'t sell.'           , 'damage'            , false, NULL),
  ('wrong code?'                        , 'coding_error'      , true , 'Stock booked under the wrong code'),
  ('thrown away-rusty'                  , 'damage'            , false, NULL),
  ('sold as set/6 by dotcom'            , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('show samples'                       , 'internal_use'      , false, NULL),
  ('damages/samples'                    , 'damage'            , true , 'Two reasons: damage and samples'),
  ('wrongly coded-23343'                , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('showroom'                           , 'internal_use'      , false, 'Used for display or showroom'),
  ('sold as 22467'                      , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('damages/showroom etc'               , 'damage'            , true , 'Two reasons: damage and showroom'),
  ('historic computer difference?....se', 'count_correction'  , true , NULL),
  ('wrongly marked carton 22804'        , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('?? missing'                         , 'loss'              , true , NULL),
  ('damages/credits from asos.'         , 'damage'            , true , 'Two reasons: damage and a credit from ASOS'),
  ('damages/dotcom?'                    , 'damage'            , true , 'Two reasons: damage and dotcom'),
  ('incorrectly put back into stock'    , 'entry_correction'  , false, NULL),
  ('crushed ctn'                        , 'damage'            , false, NULL),
  ('re-adjustment'                      , 'entry_correction'  , false, NULL),
  ('? sold as sets?'                    , 'channel_transfer'  , true , 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('barcode problem'                    , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('sold as set by dotcom'              , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('sold as 1 on dotcom'                , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('sold with wrong barcode'            , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('???'                                , 'unknown'           , false, 'No reason given'),
  ('wrongly sold as sets'               , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('wrong barcode'                      , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('sold in set?'                       , 'channel_transfer'  , true , 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('cracked'                            , 'damage'            , false, NULL),
  ('not rcvd in 10/11/2010 delivery'    , 'loss'              , false, 'Not received from supplier'),
  ('wrongly marked. 23343 in box'       , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('stock creditted wrongly'            , 'entry_correction'  , false, NULL),
  ('test'                               , 'unknown'           , true , 'Possibly a test entry'),
  ('oops ! adjustment'                  , 'entry_correction'  , false, NULL),
  ('crushed boxes'                      , 'damage'            , false, NULL),
  ('wrongly mrked had 85123a in box'    , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('wet boxes'                          , 'damage'            , false, NULL),
  ('thrown away.'                       , 'damage'            , false, NULL),
  ('possible damages or lost?'          , 'damage'            , true , 'Damage or loss; not known'),
  ('adjust'                             , 'entry_correction'  , false, NULL),
  ('water damage'                       , 'damage'            , false, NULL),
  ('can\'t find'                        , 'loss'              , false, NULL),
  ('samples/damages'                    , 'internal_use'      , true , 'Two reasons: samples and damage'),
  ('dotcom set'                         , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('incorrectly credited c550456 see 47', 'entry_correction'  , false, NULL),
  ('wet/mouldy'                         , 'damage'            , false, NULL),
  ('breakages'                          , 'damage'            , false, NULL),
  ('????missing'                        , 'loss'              , true , NULL),
  ('incorrectly made-thrown away.'      , 'damage'            , false, 'Production fault, disposed'),
  ('damaged stock'                      , 'damage'            , false, NULL),
  ('found some more on shelf'           , 'count_correction'  , false, 'Positive find recorded as an adjustment'),
  ('?display?'                          , 'internal_use'      , true , 'Used for display or showroom'),
  ('20713'                              , 'coding_error'      , true , 'Only a product code given; assumed a code mix-up'),
  ('label mix up'                       , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('thrown away-can\'t sell'            , 'damage'            , false, NULL),
  ('dagamed'                            , 'damage'            , false, 'Misspelling of damaged'),
  ('dotcom sold as set'                 , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('sold as d?'                         , 'unknown'           , true , 'Meaning unclear'),
  ('dirty, torn, thrown away.'          , 'damage'            , false, NULL),
  ('wonky bottom/broken'                , 'damage'            , false, NULL),
  ('21494'                              , 'coding_error'      , true , 'Only a product code given; assumed a code mix-up'),
  ('rusty'                              , 'damage'            , false, NULL),
  ('wet & rotting'                      , 'damage'            , false, NULL),
  ('85123a mixed'                       , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('wedding co returns?'                , 'unknown'           , true , 'Possibly customer returns booked as a write-off'),
  ('17129c'                             , 'coding_error'      , true , 'Only a product code given; assumed a code mix-up'),
  ('damges'                             , 'damage'            , false, 'Misspelling of damages'),
  ('show'                               , 'internal_use'      , false, 'Used for display or showroom'),
  ('sold as set/6 on dotcom'            , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('short'                              , 'loss'              , false, 'Delivery or count short'),
  ('dotcom multiples'                   , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('damaged/dirty'                      , 'damage'            , false, NULL),
  ('rusty connections'                  , 'damage'            , false, NULL),
  ('wet ctn'                            , 'damage'            , false, NULL),
  ('dotcom multiple'                    , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('missings'                           , 'loss'              , false, NULL),
  ('sold in wrong qnty'                 , 'coding_error'      , false, NULL),
  ('stock credited from royal yacht inc', 'entry_correction'  , true , 'Credit from a supplier or customer account'),
  ('ebay sales by the box.'             , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('show display'                       , 'internal_use'      , false, 'Used for display or showroom'),
  ('reverse mistake'                    , 'entry_correction'  , false, NULL),
  ('used for show display'              , 'internal_use'      , false, 'Used for display or showroom'),
  ('22467'                              , 'coding_error'      , true , 'Only a product code given; assumed a code mix-up'),
  ('21733 mixed'                        , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('damp and rusty'                     , 'damage'            , false, NULL),
  ('wrong ctn size'                     , 'coding_error'      , false, 'Carton size recorded wrongly'),
  ('donated to the food chain charity.' , 'donation'          , false, NULL),
  ('for show'                           , 'internal_use'      , false, 'Used for display or showroom'),
  ('broken, uneven bottom'              , 'damage'            , false, NULL),
  ('incorrectly entered. should be 2279', 'entry_correction'  , false, NULL),
  ('damaged?'                           , 'damage'            , true , NULL),
  ('amazon sold as set'                 , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('cant find'                          , 'loss'              , false, NULL),
  ('came as green?'                     , 'coding_error'      , true , 'Colour variant received under another code'),
  ('incorrect credit'                   , 'entry_correction'  , false, NULL),
  ('mixed with blue'                    , 'coding_error'      , true , 'Colour variant mix-up'),
  ('wet cartons'                        , 'damage'            , false, NULL),
  ('code mix up 72597'                  , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('sold as gold'                       , 'unknown'           , true , 'Meaning unclear'),
  ('missing (wrongly coded?)'           , 'loss'              , true , 'Loss, possibly a coding error'),
  ('invoice 506647'                     , 'unknown'           , true , 'Cites an invoice, not a reason'),
  ('dotcom sets'                        , 'channel_transfer'  , false, 'Sold through another channel or as sets, so stock moved without a sale on this line'),
  ('rex use'                            , 'internal_use'      , true , 'Assumed internal use'),
  ('bad quality'                        , 'damage'            , false, 'Quality fault'),
  ('dirty'                              , 'damage'            , false, NULL),
  ('coding mix up'                      , 'coding_error'      , false, 'Stock booked under the wrong code'),
  ('sold as c'                          , 'unknown'           , true , 'Meaning unclear'),
  ('phil said so'                       , 'unknown'           , false, 'Names an approver, not a reason'),
  ('display stands'                     , 'internal_use'      , false, 'Used for display or showroom'),
  ('non colour fast'                    , 'damage'            , false, 'Quality fault'),
  ('wet damages'                        , 'damage'            , false, NULL),
  ('broken glass'                       , 'damage'            , false, NULL),
  ('stock take'                         , 'count_correction'  , false, NULL),
  ('carton qnty was 216 not 144 as stat', 'coding_error'      , false, 'Carton quantity recorded wrongly'),
  ('wet and rotting'                    , 'damage'            , false, NULL),
  ('zebra invcing error'                , 'entry_correction'  , false, NULL),
  ('entry error'                        , 'entry_correction'  , false, NULL),
  ('?????'                              , 'unknown'           , false, 'No reason given'),
  ('rust,missing sets etc'              , 'damage'            , true , 'Two reasons: rust and missing sets'),
  ('lost?'                              , 'loss'              , true , NULL),
  ('my error - connor'                  , 'entry_correction'  , false, NULL),
  ('12\'s sold as 1?'                   , 'coding_error'      , true , 'Pack size: a 12-pack sold as a single'),
  ('wet, rusty-thrown away'             , 'damage'            , false, NULL),
  ('poor quality'                       , 'damage'            , false, 'Quality fault'),
  ('invcd as 84879?'                    , 'coding_error'      , true , 'Stock booked under the wrong code'),
  ('damages etc'                        , 'damage'            , false, NULL),
  ('wet/smashed/unsellable'             , 'damage'            , false, NULL)
AS t(reason_text, reason_code, is_tentative, mapping_note);

--Step 3: ownership and business accountability (D013)
ALTER TABLE retail.silver.ref_writeoff_reason OWNER TO `retail_data_stewards`;
ALTER TABLE retail.silver.ref_writeoff_reason
  SET TAGS ('data_owner' = 'retail_data_owners', 'data_steward' = 'retail_data_stewards');

--Step 4: evidence. The stock adjustment lines, as defined in F013
-- 4a. Shape. Expect 207 texts: damage 72, coding_error 33, channel_transfer 26, loss 20, entry_correction 20,
-- internal_use 12, unknown 11, count_correction 10, donation 3; 51 tentative
SELECT reason_code, COUNT(*) AS texts, COUNT_IF(is_tentative) AS tentative
FROM retail.silver.ref_writeoff_reason
GROUP BY ALL
ORDER BY texts DESC;

-- 4a2. Unique key. PRIMARY KEY is not enforced, so check it (target: 0 rows)
SELECT reason_text, COUNT(*) AS copies
FROM retail.silver.ref_writeoff_reason
GROUP BY reason_text
HAVING COUNT(*) > 1;

-- 4b. Completeness: every described stock adjustment line maps (target: 0 rows)
WITH adj AS (
  SELECT lower(trim(description)) AS reason_text
  FROM retail.bronze.transactions
  WHERE invoice NOT LIKE 'C%'
    AND try_cast(quantity AS INT) < 0
    AND try_cast(price AS DECIMAL(14,4)) = 0
    AND customer_id IS NULL
)
SELECT a.reason_text, COUNT(*) AS total_rows
FROM adj a
LEFT ANTI JOIN retail.silver.ref_writeoff_reason r ON r.reason_text = a.reason_text
WHERE a.reason_text IS NOT NULL
GROUP BY a.reason_text;

-- 4c. Rows by reason code, as Silver will assign them, with conservation.
-- Expect: not_given 2,689; damage 312; count_correction 146; unknown 99; channel_transfer 68; loss 59;
-- coding_error 36; entry_correction 24; internal_use 13; donation 11; no unmapped; all_rows 3,457 (F013)
WITH adj AS (
  SELECT lower(trim(description)) AS reason_text
  FROM retail.bronze.transactions
  WHERE invoice NOT LIKE 'C%'
    AND try_cast(quantity AS INT) < 0
    AND try_cast(price AS DECIMAL(14,4)) = 0
    AND customer_id IS NULL
)
SELECT coalesce(r.reason_code, CASE WHEN a.reason_text IS NULL THEN 'not_given' ELSE 'unmapped' END) AS reason_code,
       COUNT(*)                                                  AS total_rows,
       ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)          AS pct_rows,
       SUM(COUNT(*)) OVER ()                                     AS all_rows
FROM adj a
LEFT JOIN retail.silver.ref_writeoff_reason r ON r.reason_text = a.reason_text
GROUP BY 1
ORDER BY total_rows DESC;

-- 4d. Ownership and tags: four Silver tables, all owned by stewards, eight tag rows
SELECT table_name, table_owner FROM retail.information_schema.tables WHERE table_schema = 'silver';
SELECT table_name, tag_name, tag_value FROM retail.information_schema.table_tags WHERE schema_name = 'silver';

--Step 5: negative tests, run once, then comment out
-- Expect: CHECK constraint normalised_text violated (upper case)
-- INSERT INTO retail.silver.ref_writeoff_reason (reason_text, reason_code, is_tentative) VALUES ('Damaged', 'damage', false);
-- Expect: CHECK constraint valid_reason_code violated (not an allowed code)
-- INSERT INTO retail.silver.ref_writeoff_reason (reason_text, reason_code, is_tentative) VALUES ('stolen', 'theft', false);

-- Then rerun CTL_TAG_VOCABULARY and CTL_OWNERSHIP_NO_PERSON: expect 0 rows each
