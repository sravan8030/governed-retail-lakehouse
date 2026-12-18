# CI and deployment design

How a change reaches production, what Free Edition lets this project show, and what an enterprise setup adds.
Decisions D035 (pull requests and CI) and D036 (bundle); controls CH-04 to CH-06.

## 1. Path of a change today

| Step | Where | Control | Evidence |
| --- | --- | --- | --- |
| Branch and commit | Developer's clone | None; work in progress | Git history |
| Pull request | GitHub | CI check `rules-and-code` must pass (CH-04); `main` accepts nothing else (CH-05) | PR #1: red then green; direct push rejected (GH013) |
| Merge | GitHub | Merge commit keeps the PR's red and green commits in `main` | `git log` |
| Deploy | Developer's machine, `databricks bundle deploy -t prod` | Prod deploys from `main` only (CH-06); jobs run the deployed copy, not the Git folder | Deploy 17 Dec: 0 created, 5 changed, 0 deleted; deploy from another branch refused |
| Run | Databricks | Gate job (DQ-05) | Run 770695644753440 passed with the pre-adoption numbers |

CI is read-only: it holds no secrets and never connects to Databricks. Deployment is manual and runs as a person.

## 2. Prod adoption (17 Dec)

The two jobs and three pipelines were built in the UI. They were described in `databricks.yml` and `resources/`,
bound to their existing IDs with `databricks bundle deployment bind` (run history kept), and deployed. Each bind
showed a plan of updates only: UTC configuration, bundle ownership, file paths to the deployed copy, the default
edition. None was a delete or a recreate.

## 3. Dev target: designed, not built

Free Edition has one workspace, and every pipeline and notebook names the catalog `retail` directly. A dev target
would need:

1. **Catalog as a parameter.** The generator and `gold_sales.sql` write two-part names (`silver.transactions`), so
   each pipeline's `catalog: ${var.catalog}` decides where they land. Notebooks take `catalog` as a job parameter
   and run `USE CATALOG`. A CI check refuses any three-part `retail.` name in pipeline SQL or notebooks.
2. **A `retail_dev` catalog.** Schemas, groups and grants come from Terraform (16 Dec), so dev and prod are built the
   same way. Bronze and the reference tables are deep-cloned from prod. The customer key map is not cloned: dev
   gets synthetic keys, so no real customer identifier leaves prod.
3. **A `dev` target**: `mode: development` (names prefixed, schedules paused, `variables.catalog: retail_dev`).
4. **Promotion**: pull request, CI, deploy to dev, run the gate job and the evidence checks (E1 rows, G1b lines) in
   dev, merge, deploy to prod with a manual approval.

Effort: about a day and a half. Deferred to after Phase 1.

## 4. Free Edition and an enterprise setup

| Area | This project (Free Edition) | Enterprise |
| --- | --- | --- |
| Environments | One workspace; prod only | Dev, test and prod workspaces on one regional metastore; prod catalog bound to the prod workspace only |
| Deploy identity | A person, with the CLI's OAuth login | A service principal per environment; no person can deploy to prod |
| Deploy guard | `git.branch: main` in the bundle; bypassable with `--force` | Deploy permission held only by the CI service principal; GitHub environment with required reviewers before prod |
| Approvals | 0 required (GitHub refuses self-approval) | 1 or more, plus CODEOWNERS: stewards for `rules/`, owners for `pipelines/gold/` |
| Identity | Manual groups; no SSO or SCIM | SSO and SCIM from the corporate directory |
| Network | Public URL, login only | IP access lists or Private Link; conditional access in the identity provider |
| Region | Assigned: `aws:us-east-2` (F048) | Chosen for data residency |
| Infrastructure | Grants and tags by SQL scripts | Terraform for catalogs, schemas, grants and tags, with a drift check |

## 5. Access as code (Terraform, 18 Dec)

Bundles manage jobs and pipelines; Terraform manages who can use the data. `infra/terraform/grants.tf` declares all
43 grants on the 19 governed objects in `retail`, one authoritative resource per object, adopted with `import` blocks.

| Step | Control |
| --- | --- |
| Change a grant | Pull request to `grants.tf`; CI runs `terraform fmt -check` and `validate` |
| Apply | `terraform plan -out`, review, `apply` of that saved plan; nothing else is applied |
| Drift | `terraform plan` shows any grant made outside the code; red test on 18 Dec: detected and removed |

What an enterprise adds: a separate identity for access changes (not the deploy identity, and not a person), state in a
remote backend with locking, a scheduled drift `plan` that fails a workflow, and schema owners, tags and group
membership in the same code.

## 6. Open items

- Service principal as the run-as and deploy identity; then remove the `--force` route by permissions (16 Dec).
- Evidence gate in CI: after a deploy, run the gate job and fail the pipeline if `gate_results.gate_pass` is false.
- One monitored path to Gold (INC-002 action): the gate reads the batch Bronze, which the monitor doesn't watch.
