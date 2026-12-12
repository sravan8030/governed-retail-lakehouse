# Rule review log

Candidate rules proposed by tools are reviewed here before anything enters `rules/silver_transactions.yaml`.
Each candidate gets a decision and a reason. A candidate is never adopted because a tool produced it.

Decisions:
- **Accept**: catches something the governed rules miss, and the rows it flags are real defects.
- **Reject, covered**: duplicates a governed rule (named).
- **Reject, overfitted**: fixes the current range or value list, so valid future data would fail.
- **Reject, belongs elsewhere**: a value list that belongs in a reference table, or a signal that belongs in monitoring.

## Review 1: DQX profiler, 12 Dec 2026

Source: `notebooks/28_dqx_profiler.py`, DQX 0.17.2, profiled `transactions_staged` (the pipeline's staging view, before any rule), all 1,067,371 rows, 11 business columns. 16 candidates, all generated at `error` criticality. Reviewer: data steward (SK).

| # | Candidate (function, column) | Rows flagged on staged data | Decision | Reason |
| --- | --- | --- | --- | --- |
| 1 | is_not_null_and_not_empty, invoice | 0 | Reject, covered | R01 invoice_format fails a null or empty invoice |
| 2 | is_not_null_and_not_empty, invoice_type | 0 | Reject, covered | invoice_type is derived from invoice; R01 decides it |
| 3 | is_in_list [sale, cancellation, bad_debt], invoice_type | 0 | Reject, covered | R01's pattern `^[CA]?[0-9]{6}$` allows exactly these three types |
| 4 | is_not_null_and_not_empty, stock_code | 0 | Reject, covered | R02 stock_code_classified fails an empty code (no line type) |
| 5 | is_not_null_and_not_empty, line_type | 0 | Reject, covered | R02 is the line-type rule |
| 6 | is_not_null, quantity | 0 | Reject, covered | R04 quantity_is_integer (null after cast = failed) |
| 7 | min_max −509 to 529, quantity | 1,266 | Reject, overfitted; reuse in monitoring | Range is mean ± about 3 standard deviations, rounded, not a business limit. Flagged rows are large orders and their cancellations (P4, F009), mostly genuine. As an error it would quarantine real sales and break T02 value conservation |
| 8 | is_not_null, price | 0 | Reject, covered | R07 price_is_numeric |
| 9 | min_max −366 to 375, price | 634 | Reject, overfitted; reuse in monitoring | Same statistical range. Flagged rows include postage, manual lines, high-value items and bad-debt adjustments (F010, F016–F018). R08 already rules on the one business limit (no negative prices outside bad debt) |
| 10 | is_not_null, line_value | 0 | Reject, covered | line_value is derived; R17 checks it equals quantity × price |
| 11 | min_max −859 to 895, line_value | 1,127 | Reject, overfitted; reuse in monitoring | Follows from 7 and 9 |
| 12 | is_not_null, invoice_ts | 0 | Reject, covered | R11 invoice_date_parses |
| 13 | min_max 2009-12-01 to 2011-12-10, invoice_ts | 0 | Reject, covered | R12 invoice_date_in_range, with the range set from the source's stated coverage, not the data |
| 14 | is_not_empty, customer_id | 0 | Reject, covered | R14 customer_id_format (5 digits when present). The profiler correctly did not propose not-null: 22.77% of lines have no customer by design (D007) |
| 15 | is_not_null_and_not_empty, country | 0 | Reject, covered | R15 country_mapped |
| 16 | is_not_null_and_not_empty, country_code | 0 | Reject, covered | R15 (country_code comes from the reference table; never NULL by D019) |

**Result**: 0 accepted, 13 covered, 3 overfitted. No gap found in the governed rules for single-column checks.

**What the profiler cannot propose**, and the governed rules cover: cross-column logic (R06 sign vs invoice type, R17 line value), reference data (R02, R13, R15, R20), formats with business meaning (R01, R14), duplicates and source overlap (R18, R19).

**Follow-up**: candidates 7, 9 and 11 go to the monitor design (plan, 11 Dec) as warn-level outlier signals, with limits recalculated each period rather than fixed in the rules file.
