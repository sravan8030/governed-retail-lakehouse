-- 25_gate_test_broken_input.sql
-- Test the promotion gate with real bad data (plan, 8 Dec, option B), then put Bronze back exactly as it was.
-- Run each step with Run selected, in order, as yourself (pii_readers, retail_all_regions). Do not run the whole file.

-- Step 1. Record Bronze before the test. Write down the latest version number and the row count.
DESCRIBE HISTORY retail.bronze.transactions LIMIT 3;
SELECT COUNT(*) AS bronze_rows FROM retail.bronze.transactions;          -- expect 1,067,371

-- Step 2. Insert 60,000 clearly labelled bad rows: copies of real lines with an invoice number that breaks R01,
-- from a source file name that marks them as a test. Quarantine becomes (34,352 + 60,000) / 1,127,371 = 8.4%, above 5%.
INSERT INTO retail.bronze.transactions
SELECT concat('X', invoice) AS invoice, stock_code, description, quantity, invoice_date, price, customer_id, country,
       'zz_gate_test.csv' AS _source_file, current_timestamp() AS _loaded_at, _rescued_data
FROM retail.bronze.transactions
LIMIT 60000;

SELECT _source_file, COUNT(*) FROM retail.bronze.transactions GROUP BY _source_file;   -- 60,000 in zz_gate_test.csv

-- Step 3. Now run the job silver_gold_gate. Expect: silver_build succeeds, dq_checks records gate_pass false,
-- the gate takes the false branch, gold_build is skipped, gate_stopped fails the run.

-- Step 4. Put Bronze back: restore to the version noted in step 1 (replace <version>).
-- RESTORE TABLE retail.bronze.transactions TO VERSION AS OF <version>;
-- If RESTORE is refused (for example because of the row filter or the mask policy), remove the test rows instead.
-- The data is then the same as before, though Delta history shows a DELETE rather than a RESTORE:
-- DELETE FROM retail.bronze.transactions WHERE _source_file = 'zz_gate_test.csv';

-- Step 5. Prove Bronze is exactly as before
DESCRIBE HISTORY retail.bronze.transactions LIMIT 3;                     -- top entry: RESTORE
SELECT COUNT(*) AS bronze_rows FROM retail.bronze.transactions;          -- 1,067,371 again
SELECT COUNT(*) AS test_rows FROM retail.bronze.transactions WHERE _source_file = 'zz_gate_test.csv';   -- 0

-- Step 6. Run the job silver_gold_gate again: everything passes and Gold refreshes.
-- Then the evidence of both runs:
SELECT * FROM retail.dq.gate_results ORDER BY checked_at;
