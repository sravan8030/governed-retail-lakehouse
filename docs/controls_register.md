# Controls register

Every control in the governed retail lakehouse: what it protects, how it works, where its evidence is, and its last result. A control without a runnable evidence query is not in this register.

**Types.** Preventive controls stop the wrong thing happening. Guard controls stop protection being set up wrongly. Detective controls find gaps afterwards, with a target of 0 rows unless stated. Reconciliation controls prove that data moved between layers without loss.

**How controls run today.** Every control is run by hand, with Run selected, after a build or a change. Scheduling arrives with the gate job (plan, 8 Dec) and the monitor (11 Dec). Until then, "frequency" below is the intended frequency, not a schedule.

**Audit evidence lags.** The audit and lineage system tables are filled minutes to hours after the event, so audit controls confirm after the fact; Query History shows a statement at once. Most audit volume is look-ups and permission checks driven by the tag-based policies (5 Dec: about 90% of 119,674 events), so audit review is targeted at specific actions, never a read of the log.

**Owner** is the group accountable for the control working. Exceptions are rows in `retail.dq.control_exceptions` with an approver and a `review_by` date; a control ignores an exception only until that date.

## 1. Access and protection

| ID | Control | Objective | Type | Owner | Evidence | Last result | Links |
| --- | --- | --- | --- | --- | --- | --- | --- |
| AC-01 | Column-mask policy `mask_pii_pseudonymous` on schema `bronze` | Customer IDs readable only by `pii_readers` | Preventive | retail_data_stewards | `data_protection.md` section 3; sql/11 | Pass, 24 Nov | D010, D011, D012, D017 |
| AC-02 | Row filter `filter_country` on Bronze and on `gold.fact_sales`, `daily_sales`, `daily_other_lines`, `dim_customer` | Regional analysts see only their countries | Preventive | retail_data_stewards | sql/19 G6 (attached), G7 (works) | Attached: pass, 1 Dec. Analyst test fails closed; positive test cannot run on pipeline tables with one person (F061), 22 Dec | D016, F032, F061 |
| AC-03 | Customer minimised to a surrogate key | Raw customer IDs never leave `governance` | Preventive | retail_data_stewards | sql/17 E6 (raw IDs in outputs) | 0, 30 Nov | D010 |
| AC-04 | Named grants for analysts on Gold | Analysts read only listed Gold tables; never pipeline internals | Preventive | retail_data_owners | sql/20 step 3; sql/22 step 2 | 8 named grants, none inherited; 0 on internals, 5 Dec | D025, F034 |
| AC-05 | Governed tag `pii` with allowed values | No PII classification outside the agreed vocabulary | Guard | retail_data_stewards | Tag policy refuses other values | Refusal tested, 24 Nov | D017 |
| AC-06 | Policy objects owned by stewards | Pipeline builders cannot change who sees what | Guard | retail_data_owners | `data_protection.md` G2; sql/07 ownership listing | Pass, 24 Nov | D013 |
| AC-07 | `CTL_PII_COVERAGE` | Every `pii` column is masked or has an approved, unexpired exception | Detective | retail_data_stewards | sql/11, control query v3 | 0 rows, 29 Nov | D012, F028 |
| AC-08 | `CTL_METADATA_NO_SENSITIVE` | Names, comments and tags visible through `BROWSE` hold no customer IDs or emails | Detective | retail_data_stewards | sql/23 D4 | 0 rows; pattern test detects a fake ID and email, 5 Dec | D025 |
| PR-01 | Erasure procedure (`notebooks/35_erase_customer.py`) | One customer's data is removed from every copy, in an order that cannot refill it | Preventive (procedural) | retail_data_stewards | Dry run, then real run, with parameters recorded on the run; inventory before and after | `customer_key` 2878: dry run matched the inventory; real run dropped 33 lines from `feed/` and 33 from `feed_staging/`, deleted 3 files, 34 Bronze rows and 1 key-map row, 19 Dec | D042 |
| PR-02 | Erasure verification | Nothing of the erased customer remains in live data | Detective | retail_data_stewards | Verification query (journal, 19 Dec part 2): the key in Silver, quarantine, `fact_sales`, `dim_customer` and the key map; R20 `unmapped_customer` as a sentinel for an ID left in Bronze; Bronze total equals Silver plus quarantine | All five 0; sentinel 0; 1,067,337 = 1,067,337, 19 Dec | D042 |
| PR-03 | Physical purge after erasure | Erased rows leave the data files, then the history | Preventive | retail_data_stewards | `DESCRIBE HISTORY`: REORG with `applyPurge`, then VACUUM | REORG: Bronze 2 files, key map 1, all deletion vectors removed, 19 Dec. VACUUM due on or after 26 Dec | F058 |

## 2. Ownership and metadata

| ID | Control | Objective | Type | Owner | Evidence | Last result | Links |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MD-01 | `CTL_OWNERSHIP_NO_PERSON` | Every object is owned by a group or a service principal, except approved exceptions; pipeline internals listed apart | Detective | retail_data_owners | sql/07, control v2; sql/28 step 4 | 0 rows with 3 exceptions (the `dq.audit_*` views, Free Edition), 18 Dec. The 26 pipeline exceptions were retired, not renewed: pipeline objects are owned by `retail-deployer` (D037) | D013, D014, D037, F035 |
| MD-02 | `CTL_TAG_VOCABULARY` | Every tag key and value in use is approved | Detective | retail_data_stewards | sql/08 | 0 rows, 5 Dec | D017, F026 |
| MD-03 | Owner and steward tags on every Gold table | Accountability is visible in the catalog | Detective | retail_data_owners | sql/19 step 4 check; sql/22 step 3 | 8 tables tagged, 5 Dec | D025 |
| MD-04 | Exceptions expire | No exception is permanent | Guard | retail_data_owners | `review_by >= current_date()` in MD-01, AC-07, AC-08 | Built in. 26 ownership exceptions expired early on 18 Dec when their cause went away (history kept); 3 audit-view exceptions due 22 Feb 2027 | D014 |

## 3. Data quality

| ID | Control | Objective | Type | Owner | Evidence | Last result | Links |
| --- | --- | --- | --- | --- | --- | --- | --- |
| DQ-01 | 20 row rules from one rules file | Rows that can't be trusted are quarantined with every reason; warn rules flag | Preventive | retail_data_stewards (rules), retail_data_engineers (pipeline) | `rules/silver_transactions.yaml`; pipeline expectations; sql/17 E4 | 34,352 rows quarantined, 30 Nov | D022 |
| DQ-02 | Generated pipeline matches the rules file | No hand edits; the running rules are the approved rules | Preventive (CI) | retail_data_engineers | CI check `rules-and-code` (`tests/test_rules_and_code.py`) on every pull request; required to merge (CH-05) | Caught a hand edit to the generated SQL (commit ea9e122, 1 failed / 37 passed); passed after revert (15a2297), 14 Dec | D022, D035 |
| DQ-03 | Quarantine threshold (T03) | Promotion stops if more than 5% of Bronze rows are quarantined | Preventive once gated | retail_data_owners | sql/17 E3 | 3.22%, 1 Dec. Gate job on 8 Dec | D022 |
| DQ-04 | Reference tables checked on load | Mapping tables are complete and consistent before Silver uses them | Preventive | retail_data_stewards | Constraints and checks in sql/12 to sql/15, sql/18 | Pass, 28 to 30 Nov | D018 to D021, D023 |
| DQ-05 | Promotion gate job | Gold refreshes only when T01 to T04 pass (T04: no business date above 15% quarantined); a refusal is logged with its numbers | Preventive | retail_data_owners | Job `silver_gold_gate`; `retail.dq.gate_results` (append only) | Stopped 60,000 injected bad rows (8.37%), 7 Dec; T04 stopped a bad day hidden at 3.54% overall, 13 Dec (INC-002) | D029, D033, F047 |
| DQ-06 | Feed structure checks (file layout, rescued data, column completeness, duplicate file) | A source layout change or a resent file is raised the day it arrives: dropped, added or renamed column, a column sent empty, or a file with the same content as another | Detective | retail_data_engineers (feed), retail_data_owners (raise to source) | `notebooks/32_daily_monitor.py`; `retail.dq.monitor_results` (append only) | Pass on all replay days 1 to 9 Dec 2011; drift test caught added and renamed columns, 12 Dec; duplicate-file check caught a resend, 13 Dec (INC-001) | D031, D032, D033, F043, F046 |
| DQ-07 | Feed freshness against the trading calendar | A missing file on a trading day, or data on a closed day, is raised | Detective | retail_data_engineers | `monitor_results` check `freshness` | Pass 1 to 9 Dec 2011, Saturday 3 Dec correctly closed | D018, D032 |
| DQ-08 | Feed volume and value against the same weekday, season-adjusted | A truncated, duplicated or partial day is raised | Detective | retail_data_owners | `monitor_results` checks `volume_rows`, `volume_sales` | Caught the partial last day (9 Dec 2011: net sales −52%, lines −47%); still noisy in the Christmas peak (v2), tuning due 21 Dec | D032, F045 |
| DQ-09 | Feed distribution shift (PSI) and outlier share | A change in the mix of countries, invoice types, customers, quantities or prices is raised | Detective | retail_data_stewards | `monitor_results` checks `psi_*`, `outlier_share`; `monitor_profile` | Mostly warns on small single-invoice shifts (v2); smoothing due 21 Dec | D030, D032, F045 |

## 4. Reconciliation

| ID | Control | Objective | Type | Owner | Evidence | Last result | Links |
| --- | --- | --- | --- | --- | --- | --- | --- |
| RC-01 | Bronze to Silver, rows (T01) | Every Bronze row is in Silver or quarantine | Detective | retail_data_engineers | sql/17 E1 | 1,067,371 = 1,033,019 + 34,352, 1 Dec | D022 |
| RC-02 | Bronze to Silver, value (T02) | No value lost or created | Detective | retail_data_engineers | sql/17 E2 | Difference 0, 30 Nov | D022 |
| RC-03 | Silver to Gold, value | Every pound in Silver lands in Gold | Detective | retail_data_owners | sql/19 G1 | Difference 0, 1 Dec | D024 |
| RC-04 | Silver to Gold, lines | Every Silver line is in the fact, other lines or stock movements | Detective | retail_data_owners | sql/19 G1b | 0 unaccounted, 1 Dec | D023, D024 |
| RC-05 | Inside Gold | Measures add up; daily equals fact | Detective | retail_data_owners | sql/19 G2, G3 | 0, 1 Dec | D024 |
| RC-06 | Type 2 product history | Every fact line finds exactly one version; no gaps or overlaps | Detective | retail_data_owners | sql/22 P1, P2 | 1,025,277 lines, 0 missing; 0 rows, 5 Dec | D027 |
| RC-07 | Metric view to certified table | The governed measures give the same numbers as `daily_sales` | Detective | retail_data_owners | sql/29 E1 | 0 rows by day and country (net and gross sales), 22 Dec | D043, F060 |

## 5. Change and audit

| ID | Control | Objective | Type | Owner | Evidence | Last result | Links |
| --- | --- | --- | --- | --- | --- | --- | --- |
| CH-01 | Code changes through Git; the workspace Git folder only pulls | One source of truth for pipeline code | Guard | retail_data_engineers | Git history; Git folder shows no local changes | In place since 1 Dec | D026 |
| CH-02 | One-off DDL in run-once files, not scratch tabs | No accidental drops of governed objects | Guard (procedural) | retail_data_engineers | Practice after F033 | Adopted 1 Dec | F033 |
| CH-03 | Impact analysis before a change | Table lineage for scope, column lineage to prioritise, code search for filters | Guard (procedural) | retail_data_owners | Lineage graph; code search | Rule set 5 Dec | F037 |
| CH-04 | CI checks on every pull request (`rules-and-code`) | A change that breaks the rules file, the generated files, the business-date rule (D034), Python syntax or notebook format is refused before review | Preventive | retail_data_engineers | `.github/workflows/ci.yml`; `tests/test_rules_and_code.py` (38 checks); PR #1 run history | PR #1: failed on 5f53edb (pytest collected a notebook), passed 176c6c5 and e8f789a, failed the red test ea9e122, passed 15a2297, 14 Dec | D034, D035, F050 |
| CH-05 | `main` protected by ruleset `protect-main` | `main` changes only through a pull request whose CI check passed; no force push, no deletion, no bypass (admin included) | Preventive | retail_data_owners | GitHub ruleset; rejected direct push | Direct push to `main` rejected (GH013: pull request required, check `rules-and-code` expected); PR #1 merged as 9d9df94, 14 Dec. Required approvals 0 (solo project) | D035, F050 |
| CH-06 | Prod jobs and pipelines deployed from the bundle by CI | Prod runs only reviewed code from `main`, deployed by the service principal; no UI edits, no runs from the Git folder | Preventive | retail_data_engineers | `databricks.yml`, `resources/`, `.github/workflows/deploy.yml`; deploy run logs | 17 Dec: adopted by bind, deployed by a person. 18 Dec: deployed by `retail-deployer` from CI (0 created, 5 changed, 0 deleted), gate run 809788466022212 passed | D036, D038, F051, F053 |
| CH-07 | Release approval before prod | No deploy reaches prod without an explicit approval, recorded with who and when | Preventive | retail_data_owners | GitHub environment `prod` (main only, required reviewer, no admin bypass); run history | Deploy #1 stopped at Waiting and rejected (deploy job never ran); later runs approved, 18 Dec. Approver is the developer (solo) | D038 |
| CH-08 | Code owners per path | A change to rules, Gold, access or deployment needs approval from the accountable group | Preventive (designed; not enforced) | retail_data_owners | `.github/CODEOWNERS`; CI check that every path exists and has an owner | Map in place, 18 Dec. Enforcement off: one maintainer, and GitHub refuses self-approval | D039 |
| AC-09 | Prod runs as a service principal with access through groups | Jobs and pipelines never use a person's rights; every privilege the run needs is granted explicitly to a group | Preventive | retail_data_owners | `databricks.yml` run_as (CI check); `sql/28` grants and verification; group members in the UI | Run 1099482812601248 passed as `retail-deployer`; results, grants and filters unchanged, 18 Dec | D037, F052 |
| AC-10 | Grants as code, with drift detection | Every grant on `retail` is declared, reviewed and reproducible; a grant made outside the code is detected | Preventive and detective | retail_data_owners | `infra/terraform/grants.tf`; `terraform plan` (no changes); CI `terraform` job (format, validate) | Adopted 43 grants on 19 objects with no change; a manual grant on `gold.daily_sales` detected (1 to change) and removed; first change by pull request (owners read `governance.country_access`: 1 added, 1 changed; key map unchanged), 18 Dec. 20 objects. Drift plan run by hand, not scheduled | D040, F054 |
| DC-01 | Data contracts valid and in step with the code | Every contract is valid ODCS, and its columns equal what the code produces or expects | Preventive (CI) | retail_data_owners | `contracts/*.odcs.yaml`; vendored ODCS v3.1.0 schema; CI checks | 2 contracts valid; columns match the Gold SQL and the monitor; red test failed 3 checks, 19 Dec | D041, F055 |
| DC-02 | Contract quality checks on `daily_sales` | Consumers' promise holds: unique by date and country, net-sales identity, reconciliation to Silver, rows only on trading days, every trading day present | Detective | retail_data_owners | SQL checks in `contracts/daily_sales.odcs.yaml` | All five 0, run by hand on 19 Dec. Not yet run automatically | D041, F055 |
| AU-01 | Permission changes reviewed | Every grant and revoke on `retail` is attributable | Detective | retail_data_owners | sql/23 A3 | All changes attributable: 1 Dec schema-level REVOKE and 5 named grants; 5 Dec 3 named grants, 5 Dec | D025 |
| AU-02 | Drops of governed objects reviewed | Every drop in `retail` is attributable | Detective | retail_data_owners | sql/23 A4 | 1 Dec incident confirmed: 5 views dropped 12:31 IST, backing tables at 13:58 IST rebuild, 5 Dec | F033 |
| AU-03 | Writers to Gold | Only the Gold pipeline writes to Gold | Detective | retail_data_owners | sql/23 A2 and follow-up | Only `gold_sales` since 1 Dec. Earlier writers all 30 Nov: the SQL-editor run of `gold_sales.sql`, 5 system pipelines it created, and Silver while misconfigured, 5 Dec | F033, F035 |
| AU-04 | Readers of certified products | Who uses `daily_sales`, and through what | Detective | retail_data_stewards | sql/23 A1 | 2 reads, both evidence queries on 1 Dec, 5 Dec | |

## 6. Known gaps

| Gap | Effect | Plan |
| --- | --- | --- |
| Controls run by hand | A control can be skipped | Gate job (8 Dec), monitor (11 Dec) and CI checks (CH-04, 14 Dec) are automated; the evidence SQL is still manual and the deploy is run by hand (CH-06, 17 Dec): evidence gate after deploy, in the CI design note |
| Admin override and pipeline ownership | The developer is also workspace admin (can override any permission) and, on Free Edition, owner of the three pipelines (only "System user" can change it) | Separate platform-admin group in an enterprise; pipelines created by CI so they are never person-owned |
| No dev environment | Changes are first run in prod; only CI and the gate protect it | Dev target designed in `docs/ci_design.md`; built after Phase 1 |
| No independent approval of changes | One person writes, merges and approves the release; CI is the only second line | GitHub refuses self-approval. CODEOWNERS map in place (CH-08); a team creates the GitHub teams, sets required approvals to 1 or more and turns on "Require review from Code Owners" |
| Gold net sales not reconciled to Silver by date | A wrong day inside the total is not seen (completeness by trading day is now checked, DC-02) | Reconciliation by business date, with the dashboard (21 Dec) |
| Monitor covers the feed, not the Bronze Silver reads | A problem on the batch path reaches the gate unmonitored (INC-002) | One monitored path to Gold, with the bundle (15 Dec) |
| Monitor thresholds tuned on the days they were judged on | Its false-positive rate is not known | v3 (week-level seasonal factor, separate sales bands, PSI smoothing) validated on a holdout, 3 to 14 Oct 2011, with the dashboard (21 Dec) |
| Run-as identity broader than needed | `retail-deployer` is in `retail_data_engineers`, the group that owns the catalog and the bronze, silver and gold schemas | Grants are now code (AC-10); next, schema and catalog owners in Terraform, then move ownership to an admin group and give engineers only USE, CREATE and MODIFY where they write |
| Drift check not scheduled; Terraform runs as a person | A manual grant is found only when someone runs `plan` | Terraform identity and remote state, then a scheduled `plan` in CI that fails on drift |
| `daily_sales` not certified | Analyst row-filter positive test cannot run on pipeline tables with one person (F061) | Certify with the limit stated, or after a group-owned test table proves the filter; in an enterprise, a second person runs the test |
| Production depends on a person's groups (F062) | Pipelines and three audit views are owned by the developer; removing their groups breaks prod runs | Pipelines created by CI as a service principal; check ownership before any group change |
| Contract checks run by hand; feed contract unsigned | A broken promise is found only when someone runs the checks; the source has not agreed the resend rule | Run DC-02 after each gate run; source owner sign-off |
| Manual lines and fees undefined | Part of other lines can't be classified as cost or revenue | Business owner question 6 |
| Erasure trace in the Delta log (F056) | The erased customer's ID is readable through `DESCRIBE HISTORY` on Bronze | Ages out with log retention (about 18 Jan; check then). Test a semi-join delete so the next erasure records no literal |
| Retention not decided | Data and copies are kept without a stated end date | Candidates in `data_protection.md` section 9; owners decide |
| Erasure needs a person with full access | Notebook 35 must run as a member of `pii_readers` and `retail_all_regions`; not yet a job run by the service principal | Make it a job with parameters, run as `retail-deployer`, started by stewards |
