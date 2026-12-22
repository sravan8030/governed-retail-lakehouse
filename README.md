# Governed Retail Lakehouse

A hands-on build of a governed lakehouse on Databricks Free Edition, using the *Online Retail II* transactions dataset (1,067,371 invoice lines, Dec 2009 to Dec 2011). The focus is governance: where each control sits, which policy objective it serves, and what evidence it leaves behind. Every control in this repo has a runnable evidence query and a recorded result.

**Status (22 Dec 2026):** Phase 1 is built except consumption (dashboard, metric view, Genie), cost and sharing, which are in progress. A full write-up and walkthrough follow on 23 Dec.

## What this project shows

**Governance in Unity Catalog**
- Medallion layers (Bronze, Silver, Gold) in one catalog, each schema with a stated purpose and an owning group
- PII classification with governed tags; customer IDs masked by a tag-based (ABAC) policy; row filter by country
- Customer pseudonymised to a surrogate key, with a restricted key map owned by stewards
- Ownership by groups and a service principal, never by people, checked by a detective control with expiring exceptions
- Audit and lineage from system tables: who granted, dropped, wrote and read what

**Data quality**
- Business definitions and critical data elements agreed before building (`docs/definitions.md`)
- 20 DQ rules as YAML, each traced to a profiling finding; the Silver pipeline SQL is generated from the rules file
- Quarantine with reasons; a gate job that stops Gold when Silver fails, tested with deliberately broken input
- Reconciliation Bronze to Silver to Gold, to the row and to the penny
- Daily feed monitoring (volume, sales, freshness against a trading calendar), a severity model and two simulated incidents with post-mortems

**Change control**
- CI on every pull request: rules, generated code, bundle settings, contracts and Terraform checked (58 tests); `main` protected
- Prod defined as a Databricks Asset Bundle, deployed only by GitHub Actions after merge and an approved release, running as a service principal with a scoped, short-lived secret
- Unity Catalog grants as Terraform code, adopted without change, with drift detection
- CODEOWNERS mapping each part of the repo to the group that must approve it

**Contracts and privacy**
- Data contracts in ODCS v3.1.0 for the certified Gold table and the inbound feed, validated in CI and tied to the code
- Right to erasure, end to end: one customer removed from files, Bronze, the key map and every derived table, verified without the ID, then purged from Delta history (`docs/data_protection.md` section 8)

**Planned (21 to 24 Dec):** governed metric view, AI/BI dashboard with a DQ scorecard, Genie space limited to certified Gold, Unity Ontology review, monitor v3, cost and Delta Sharing notes.

## Repository layout

| Path | Contents |
| --- | --- |
| `sql/` | Setup, governance, evidence and one-off DDL, numbered in run order |
| `rules/` | DQ rules as YAML; `generated/` holds the DQX version built from them |
| `pipelines/` | Lakeflow declarative pipelines: streaming Bronze, Silver, Gold |
| `notebooks/` | Gate checks, monitor, incident replays, erasure procedure (exported as source) |
| `pgms/` | Helper programs, including the generator that builds the Silver pipeline from the rules |
| `databricks.yml`, `resources/` | The bundle: prod target, jobs, pipelines, permissions |
| `infra/terraform/` | Unity Catalog grants as code |
| `contracts/` | ODCS data contracts and the official schema they are validated against |
| `.github/` | CI and deploy workflows, CODEOWNERS |
| `tests/` | CI checks and small sample files |
| `docs/` | Definitions, decisions, findings, controls register, data protection, incidents, CI design |
| `journal.md` | Day-by-day build log with the evidence for each step |

## Where the evidence is

| Question | Document |
| --- | --- |
| What does each control do, and when did it last pass? | `docs/controls_register.md` |
| Why was it built this way? | `docs/decisions.md` (D001–D042) |
| What was found in the data and the platform? | `docs/findings.md` (F001–F059) |
| How is personal data protected and erased? | `docs/data_protection.md` |
| What happens when something breaks? | `docs/incidents.md` |
| How do changes reach prod? | `docs/ci_design.md` |

## Progress

| Dates | Focus | Status |
| --- | --- | --- |
| 30 Oct – 14 Nov | Setup, Bronze load, profiling, definitions and CDEs | Done |
| 16 – 28 Nov | Unity Catalog governance: ownership, tags, masking, row filter, reference data | Done |
| 29 Nov – 5 Dec | Silver from rules, Gold star schema, lineage, audit, controls register | Done |
| 7 – 14 Dec | DQX, gate job, profiler review, streaming ingestion, monitoring, incidents | Done |
| 14 – 19 Dec | CI, bundle, service principal, deploy on merge, Terraform grants, contracts, erasure | Done |
| 21 – 24 Dec | Consumption, cost and sharing, write-up | In progress |

## Platform limits

Built on Databricks Free Edition: one user, one workspace, serverless only. Where a control needs more than that (separate people, environments or network isolation), the repo records the design and the limit rather than claiming it was done. See the known gaps in `docs/controls_register.md`.

## Dataset

*Online Retail II*, UCI Machine Learning Repository. The raw data is not stored in this repository; download it from the UCI site and check the licence there.
