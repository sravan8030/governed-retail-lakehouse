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
2. A critical data element (CDE) or PII involved raises the tier by one.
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
