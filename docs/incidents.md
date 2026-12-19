# Incidents

Data incidents for the governed retail lakehouse: the severity model, then one post-mortem per incident, newest first.
Two incidents were simulated on purpose (plan, 14 Dec) to test detection, triage and response end to end.

## Severity model

| Tier | Definition | Examples | Respond within | Resolve within | Who is told |
| --- | --- | --- | --- | --- | --- |
| Sev 1, Critical | Wrong or exposed data has reached consumers: certified Gold numbers wrong, or PII or row-level security breached | `daily_sales` understated; a customer ID unmasked for an analyst | 1 hour | 1 business day (contained within 4 hours) | Data owner, stewards, consumers of the product |
| Sev 2, High | A problem was stopped before consumers, but it blocks or delays a refresh, or affects a critical data element | Gate stopped Gold; a trading day's file missing; volume alert on the feed | 4 hours | Same business day | Data owner, stewards |
| Sev 3, Medium | Quality degraded within tolerance, or a non-critical attribute affected | PSI warn; a new column rescued but not used downstream; description variants | Next business day | 5 business days | Stewards |
| Sev 4, Low | No data impact: metadata, documentation, or a false positive needing tuning | Missing tag or comment; a monitor threshold too tight | Weekly review | Backlog | Steward who owns the control |

Classification rules:

1. Reached consumers means Sev 1, whatever the volume.
2. A critical data element (CDE) or PII involved raises the tier by one, but only to Sev 1 when the data has reached consumers (wording corrected 13 Dec during INC-001 triage).
3. A monitor alert is not automatically Sev 1: an alert on the feed that the gate contains is Sev 2.
4. The tier is set at triage and can change as impact becomes clear; every change is logged with its reason.

## Post-mortem template

- **Summary**: one or two sentences
- **Tier**: and any change with its reason
- **Timeline** (UTC): planted or started → detected → triaged → contained → fixed → closed
- **Detection**: how, by which control, time to detect
- **Impact**: rows and value affected; downstream objects (lineage); consumers
- **Root cause**: category (source, transformation, control gap, process) and the cause itself
- **Fix**: what was done, with evidence
- **What failed or was missing**: the control and why
- **Actions**: action, owner, due date, status
- **Lessons**

## Incident log

| ID | Date | Title | Tier | Detected by | Time to detect | Time to resolve | Status |
| --- | --- | --- | --- | --- | --- | --- | --- |
| INC-002 | 2026-12-13 | A day of negative prices passed the gate and disappeared from Gold (simulated) | Sev 1 | No control (found by the exercise); T04 added | Not detected | 9 min from discovery to verified fix | Closed; one action open |
| INC-001 | 2026-12-13 | A day's file resent under a new name loaded twice (simulated) | Sev 2 | DQ-08 monitor volume checks | 3 min 14 s | 22 min (to verified fix) | Closed; one action open |

## INC-002: a day of negative prices passed the gate and disappeared from Gold (simulated)

**Summary**: the source sent every priced line of Tuesday 15 Nov 2011 with a negative price. Silver's R08 quarantined all 3,421 lines, but the gate measures the quarantine rate over the whole table (T03), where one day is 0.32% of rows: the rate rose only from 3.22% to 3.54%, the gate passed, and Gold refreshed without the day. `daily_sales` lost £57,972.72 of net sales, and because Saturdays are also missing from `daily_sales`, the gap looked like a closed day. No control detected it.

**Tier**: Sev 1. Wrong data reached a Gold product analysts read through named grants (D025), even though it is not yet certified (F032).

**Timeline (UTC, 13 Dec 2026)**

| Time | Event |
| --- | --- |
| 16:00:50 | 3,421 prices on 15 Nov made negative in `retail.bronze.transactions` (planted) |
| ~16:01 | Gate job run 632370597984140 starts |
| 16:02:40 | Gate check: quarantine 37,737 rows, 3.54% of the table, under 5%: pass |
| ~16:04 | `gold_build` refreshes Gold; 15 Nov disappears from `daily_sales` |
| ~16:05 | Found by the exercise's evidence query (notebook 34, cell 3), not by any control |
| ~16:06 | Triage: Sev 1, impact sized, root cause identified |
| 16:10:07 | Bronze restored: 3,421 prices reversed (contained) |
| 16:11:22 | Gate run 973830911578825 passes; Gold rebuilt (fixed) |
| ~16:14 | Verified: no negative prices; 15 Nov back to £57,972.72 and 3,383 lines; quarantine 34,352 |

**Detection**: none. The gate passed; the monitor checks the streaming Bronze, not the batch path Silver reads (D031). Undetected, the gap would have lasted until a consumer noticed a weak week, likely days later. Gold was wrong for about 8 minutes only because the exercise looked.

**Impact**

| Object | Effect | Evidence |
| --- | --- | --- |
| `silver.transactions` | 3,385 lines missing (1,029,634 instead of 1,033,019) | gate_results |
| `dq.transactions_quarantine` | 3,421 lines for 15 Nov with `negative_price` first (36 were already quarantined for other reasons) | quarantine by primary reason |
| `gold.daily_sales` | 15 Nov row gone: £57,972.72 net sales, 3,383 fact lines | daily_sales 8 to 22 Nov |
| `gold.fact_sales`, `daily_other_lines` | 15 Nov lines missing | built from Silver |
| Consumers | Weekly net sales understated by about one day in five; the gap looks like a closed day | |

**Root cause**: control gap. T03 compares quarantined rows with the whole table, so any failure confined to one day is diluted by every other day. Quarantine did its job (R08 caught every bad line); the gate asked the wrong question.

**Fix**: reversed the exact change in Bronze (time travel is unavailable on the row-filtered table, F040; the plant was checked first to have no negative prices, so the reversal is exact), then reran the gate job. Verified against the before-state.

**What failed or was missing**

- The gate had no per-day view: a day can be almost entirely quarantined while the table-wide rate barely moves.
- No reconciliation of Gold by business date: a missing trading day in `daily_sales` is not checked against the trading calendar or Silver.
- The monitor covers the feed, not the batch Bronze that Silver reads.

**Actions**

| Action | Owner | Due | Status |
| --- | --- | --- | --- |
| Add T04 to the gate: quarantined share per business date, excluding `source_overlap`, at most 15% (worst normal day 5.9%) | retail_data_engineers | 13 Dec 2026 | Done: rules file, notebook 26, gate_results columns. Proven: clean run 321293600252369 passed (worst day 16 Jan 2011, 0.058824); replanted run 666831331941965 failed T04 only (15 Nov 2011, 0.993033; T03 passed at 3.54%); Gold kept 15 Nov at £57,972.72. Restored 16:32:47 UTC; run 230106553338782 passed, 15 Nov £57,972.72 and 3,383 lines, quarantine 34,352 |
| Check Gold for every trading day: `daily_sales` has a row for each trading day in the calendar, and its net sales reconcile to Silver by date | retail_data_stewards | 21 Dec 2026 (with the dashboard) | Part done 19 Dec: contract checks DC-02, rows only on trading days and every trading day present, both 0. Reconciliation by date still open |
| Point the monitor at the Bronze that Silver reads, or make Silver read the stream, so one monitor covers the path to Gold | retail_data_engineers | 15 Dec 2026 (bundle) | Open |

**Lessons**

- A threshold over the whole table hides any failure confined to a slice: check the slices that matter to consumers (days, countries, products).
- Quarantine working is not the same as the product being right: the gate must ask whether what is left is complete.
- Missing data can look like normal data: a lost trading day looks like a closed day unless something checks against the calendar.

## INC-001: a day's file resent under a new name loaded twice (simulated)

**Summary**: the source resent 2 Dec 2011 as `transactions_2011-12-02_resend.csv`. Auto Loader loaded it as a new file, doubling the day in the streaming Bronze and in one downstream table. The monitor's volume checks alerted on the first scheduled run; the file was removed and the pipeline fully refreshed. No consumer was affected.

**Tier**: Sev 2. Nothing reached consumers: the stream feeds only the AUTO CDC comparison tables, which have no analyst grant (D031, D032). Quantity and price are CDEs, which under the first wording of rule 2 would have made it Sev 1; the rule was corrected during triage so that a CDE raises the tier to Sev 1 only when data has reached consumers.

**Timeline (UTC, 13 Dec 2026)**

| Time | Event |
| --- | --- |
| 13:44:25 | Resend placed in `landing/feed` (planted) |
| ~13:46 | Scheduled run of `feed_monitor_daily` (run 312153786433430) starts |
| 13:46:56 | Resend loaded into `retail.bronze.transactions_stream` |
| 13:47:39 | Monitor writes alerts: volume_rows, volume_sales (detected) |
| ~13:50 | Triage: impact by lineage, tier set to Sev 2, rule 2 corrected |
| 13:56:37 | Resend removed from the landing folder (contained) |
| 13:57 to 14:00 | `bronze_stream` Full refresh all (fixed) |
| ~14:06 | Re-check run 894314814166488 for 2 Dec (verified) |

**Detection**: DQ-08 volume checks, monitor v2. Lines 5,760 vs 2,551 expected (+126%, alert); net sales £111,214 vs £46,971 (+137%, alert). Time to detect: 3 min 14 s from the file landing, which is one scheduled run.

**Impact**

| Object | Effect | Evidence |
| --- | --- | --- |
| `bronze.transactions_stream` | 2 Dec loaded twice: 2,880 + 2,880 lines | rows by `_source_file` |
| `silver.product_description_events` | 2 Dec events doubled: 5,652 instead of 2,826 | count by date; lineage system table |
| `gold.dim_product_cdc` | No change: identical events are not changes in a type 2 history | 9,660 versions before and after the clean rebuild |
| Silver, Gold sales, `daily_sales` | Not affected: they read the batch Bronze | D031 |

**Root cause**: source process (a resend under a new name) meeting a platform behaviour: Auto Loader recognises files by name and path, not content, so "each file loaded once" does not mean "each record loaded once".

**Fix**: removed the resent file, then Full refresh of `bronze_stream`, which rebuilt the stream and both downstream tables from the 604 daily files. Verified: 1,044,848 rows, 604 files, 0 resend rows; 2,826 events for 2 Dec; 9,660 CDC versions; monitor re-check of 2 Dec back to normal volumes.

**What failed or was missing**

- No check for a file whose content duplicates another. The monitor's file_layout check listed two files for 2 Dec and passed both: the clue was in the evidence, but no rule acted on it.
- PSI checks could not see it: a duplicate has the same distribution, and v2's mix checks count distinct invoices, so doubled lines leave the mix unchanged.
- Volume checks caught it only because the duplicate was a whole day. A resend of part of a day, or of a quiet Sunday into a busy week, could fall inside the ±30% band.

**Actions**

| Action | Owner | Due | Status |
| --- | --- | --- | --- |
| Add a duplicate-file check to the monitor: more than one file for a business date, or two files with the same content signature, raises an alert | retail_data_engineers | 13 Dec 2026 | Done: notebook 32 v2.1. Proven on run 832571894396106 with the resend planted again: duplicate_file alert naming both files as identical. Its first attempt failed with ARITHMETIC_OVERFLOW (64-bit hash sum; fixed by summing as DECIMAL(38,0)), then succeeded on repair |
| Correct severity rule 2 (CDE raises to Sev 1 only when consumers are reached) | retail_data_stewards | 13 Dec 2026 | Done |
| Agree with the source that resends replace, not add to, the original file; record in the data contract | retail_data_owners | 17 Dec 2026 (contract) | Recorded 19 Dec in `contracts/transactions_feed.odcs.yaml` (quality rule resend-replaces), status proposed: awaiting the source owner's sign-off |

**Lessons**

- Exactly once per file is not exactly once per record; content needs its own check.
- Evidence that nobody tests is not a control: the two files were listed and passed.
- Distribution checks are blind to duplication by design; volume and content checks are needed alongside them.
- A new control is not done until it has caught the failure it exists for: this one failed on its first run.

