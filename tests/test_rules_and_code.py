"""Checks run by CI on every pull request and on every push to main (.github/workflows/ci.yml).

    pip install -r requirements-dev.txt
    pytest -q

What they prove:
1. The rules file is valid, and the validator rejects each kind of broken rule.
2. The generated files (pipeline SQL, DQX checks, rule-to-CDE mapping) match the rules file,
   so nobody edited a generated file by hand or changed a rule without regenerating (D022).
3. Every rule reaches the pipeline: each rule's outcome name appears in the generated SQL.
4. Business date is derived from invoice_ts in one place only, the Silver pipeline (D034, F049).
5. Every Python file compiles, and notebooks keep the format the workspace writes
   (no diff noise between the Git folder and the repo).
6. The bundle (databricks.yml, resources/) points at files that exist, pins UTC in every pipeline and
   every notebook a job runs (D034), deploys prod from main only, and never retries an evidence task (D036).
7. The data contracts are valid ODCS v3.1.0 and match the code: the daily_sales contract lists exactly the
   columns the Gold SQL produces, and the feed contract lists exactly the columns the monitor expects (D041).
"""
import copy
import importlib.util
import re
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parent.parent

spec = importlib.util.spec_from_file_location("generator", ROOT / "pgms" / "generate_silver_pipeline.py")
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)


def read(path):
    # Normalise line endings so the check also works on a Windows checkout (.gitattributes text=auto).
    return path.read_text(encoding="utf-8").replace("\r\n", "\n")


@pytest.fixture(scope="module")
def doc():
    return yaml.safe_load(gen.RULES.read_text(encoding="utf-8"))


# ---------- 1. Rules file ----------

def test_rules_file_is_valid(doc):
    assert gen.validate(doc) == []


def _first_rule(doc, **changes):
    bad = copy.deepcopy(doc)
    bad["rules"][0].update(changes)
    return bad


BROKEN = {
    "missing expression": lambda d: _first_rule(d, expression=""),
    "missing cde": lambda d: _first_rule(d, cde=None),
    "bad criticality": lambda d: _first_rule(d, criticality="fatal"),
    "bad dimension": lambda d: _first_rule(d, dimension="freshness"),
    "duplicate id": lambda d: _first_rule(d, id=d["rules"][1]["id"]),
    "duplicate on_fail": lambda d: _first_rule(d, on_fail=d["rules"][1]["on_fail"]),
    "no rules": lambda d: {**d, "rules": []},
}


@pytest.mark.parametrize("case", BROKEN)
def test_validator_rejects_broken_rules(doc, case):
    assert gen.validate(BROKEN[case](doc)), f"validator accepted a rules file with {case}"


# ---------- 2. Generated files in sync ----------

@pytest.mark.parametrize("target, build", [
    (gen.OUT, gen.generate),
    (gen.DQX_OUT, gen.generate_dqx),
    (gen.MAP_OUT, gen.generate_mapping),
])
def test_generated_file_matches_rules(doc, target, build):
    assert read(target) == build(doc), (
        f"{target.relative_to(ROOT)} does not match the rules file. "
        "Run: python pgms/generate_silver_pipeline.py, and never edit generated files by hand.")


# ---------- 3. Every rule reaches the pipeline ----------

def test_every_rule_outcome_is_in_the_pipeline(doc):
    sql = read(gen.OUT)
    missing = [r["id"] for r in doc["rules"] if r["on_fail"] not in sql]
    assert not missing, f"rules not in the generated pipeline: {missing}"


# ---------- 4. Business date derived once (D034) ----------

DATE_FROM_TS = re.compile(r"(to_date|date|cast)\s*\(\s*(\w+\.)?invoice_ts\b", re.IGNORECASE)
ALLOWED = {ROOT / "pipelines" / "silver" / "silver_transactions.sql", ROOT / "pgms" / "generate_silver_pipeline.py"}


def test_business_date_is_derived_only_in_silver():
    offenders = []
    for folder, pattern in [("pipelines", "**/*.sql"), ("sql", "*.sql"), ("notebooks", "*.py")]:
        for path in sorted((ROOT / folder).glob(pattern)):
            if path in ALLOWED:
                continue
            for n, line in enumerate(read(path).split("\n"), 1):
                if DATE_FROM_TS.search(line):
                    offenders.append(f"{path.relative_to(ROOT)}:{n}")
    assert not offenders, ("derive dates from business_date, not invoice_ts (D034): " + ", ".join(offenders))


# ---------- 5. Code compiles; notebooks in workspace format ----------

PY_FILES = sorted([*(ROOT / "notebooks").glob("*.py"), *(ROOT / "pgms").glob("*.py"), *(ROOT / "tests").glob("*.py")])
NOTEBOOKS = sorted((ROOT / "notebooks").glob("*.py"))


@pytest.mark.parametrize("path", PY_FILES, ids=lambda p: str(p.relative_to(ROOT)))
def test_python_compiles(path):
    compile(read(path), str(path), "exec")


@pytest.mark.parametrize("path", NOTEBOOKS, ids=lambda p: p.name)
def test_notebook_format(path):
    text = read(path)
    assert text.startswith("# Databricks notebook source\n"), "first line must be '# Databricks notebook source'"
    assert not text.endswith("\n"), "the workspace saves notebooks without a final newline; remove it to avoid diffs"


# ---------- 6. Bundle (D036) ----------

RESOURCES = ROOT / "resources"
UTC_PIN = 'spark.conf.set("spark.sql.session.timeZone", "UTC")'


def _bundle(kind):
    out = {}
    for f in sorted(RESOURCES.glob("*.yml")):
        out.update((yaml.safe_load(f.read_text(encoding="utf-8")).get("resources") or {}).get(kind) or {})
    return out


def _notebook_tasks():
    for job_key, job in _bundle("jobs").items():
        for t in job["tasks"]:
            if "notebook_task" in t:
                yield job_key, t


def test_prod_deploys_from_main_only():
    prod = yaml.safe_load((ROOT / "databricks.yml").read_text(encoding="utf-8"))["targets"]["prod"]
    assert prod["mode"] == "production" and prod["git"]["branch"] == "main"


def test_prod_runs_as_service_principal():
    # Prod never runs with a person's rights (D037): run_as names a service principal, not a user.
    run_as = yaml.safe_load((ROOT / "databricks.yml").read_text(encoding="utf-8"))["targets"]["prod"]["run_as"]
    assert "service_principal_name" in run_as and "user_name" not in run_as


@pytest.mark.parametrize("key", sorted(_bundle("pipelines")))
def test_pipeline_pins_utc_and_files_exist(key):
    p = _bundle("pipelines")[key]
    assert p.get("configuration", {}).get("spark.sql.session.timeZone") == "UTC", "pin UTC (D034)"
    for lib in p["libraries"]:
        assert (RESOURCES / lib["file"]["path"]).resolve().is_file(), lib["file"]["path"]


@pytest.mark.parametrize("job_key, task", list(_notebook_tasks()), ids=lambda v: v if isinstance(v, str) else v["task_key"])
def test_job_notebook_exists_and_pins_utc(job_key, task):
    path = (RESOURCES / task["notebook_task"]["notebook_path"]).resolve()
    assert path.is_file(), f"{job_key}.{task['task_key']}: {path} missing"
    assert UTC_PIN in read(path), f"{path.name} must pin UTC (D034)"


def test_evidence_tasks_never_retry():
    # Tasks that write evidence rows (gate results, monitor results) must not retry: one run, one row (D029).
    for job_key, task in _notebook_tasks():
        if task["task_key"] in {"dq_checks", "gate_stopped", "monitor"}:
            assert task.get("max_retries") == 0, f"{job_key}.{task['task_key']} must not retry"


def test_deploy_only_from_protected_environment():
    # The prod secret is read only by the deploy job, through the GitHub environment `prod` (D038);
    # the pull-request workflow never references a secret.
    deploy = yaml.safe_load((ROOT / ".github/workflows/deploy.yml").read_text(encoding="utf-8"))
    ci = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
    on = deploy.get("on") or deploy.get(True)
    assert on["push"]["branches"] == ["main"] and "pull_request" not in on
    assert deploy["jobs"]["deploy-prod"]["environment"] == "prod"
    assert "secrets." not in ci


def test_bundle_root_not_in_a_person_home():
    root = yaml.safe_load((ROOT / "databricks.yml").read_text(encoding="utf-8"))["targets"]["prod"]["workspace"]["root_path"]
    assert "@" not in root, "prod artifacts and state must not live in a person's folder (D038)"

def test_no_person_can_manage_prod():
    # Only the service principal manages prod (D038). A person may appear only as a declared pipeline owner,
    # the Free Edition exception (F053), never with CAN_MANAGE.
    top = yaml.safe_load((ROOT / "databricks.yml").read_text(encoding="utf-8"))["permissions"]
    assert not [p for p in top if "user_name" in p], "no person in the bundle-wide permissions"
    for kind in ("jobs", "pipelines"):
        for key, res in _bundle(kind).items():
            for p in res.get("permissions", []):
                assert not ("user_name" in p and p["level"] != "IS_OWNER"), f"{kind}.{key}: person with {p['level']}"


def test_codeowners_paths_exist_and_have_owners():
    # Every path in CODEOWNERS names an owner and still exists, so a rename can't silently drop a reviewer (D039).
    lines = [l.split() for l in read(ROOT / ".github" / "CODEOWNERS").split("\n") if l.strip() and not l.startswith("#")]
    assert lines and lines[0][0] == "*", "first rule must be the default owner"
    for parts in lines:
        assert len(parts) >= 2 and all(o.startswith("@") for o in parts[1:]), f"no owner: {parts}"
        if parts[0] != "*":
            assert (ROOT / parts[0].strip("/")).exists(), f"CODEOWNERS path missing: {parts[0]}"
    for must in ("/rules/", "/pipelines/gold/", "/sql/", "/databricks.yml", "/.github/"):
        assert must in [p[0] for p in lines], f"{must} must have a code owner"


# ---------- 7. Data contracts (D041) ----------

import ast
import json

import jsonschema

CONTRACTS = ROOT / "contracts"
ODCS_SCHEMA = json.loads(read(CONTRACTS / "schema" / "odcs-json-schema-v3.1.0.json"))


def _contract(name):
    return yaml.safe_load(read(CONTRACTS / name))


@pytest.mark.parametrize("name", sorted(p.name for p in CONTRACTS.glob("*.odcs.yaml")))
def test_contract_is_valid_odcs(name):
    validator_cls = jsonschema.validators.validator_for(ODCS_SCHEMA)
    errors = [f"{list(e.path)}: {e.message}" for e in validator_cls(ODCS_SCHEMA).iter_errors(_contract(name))]
    assert not errors, "\n".join(errors[:10])


def _gold_columns(table):
    sql = read(ROOT / "pipelines" / "gold" / "gold_sales.sql")
    start = sql.index(f"CREATE OR REFRESH MATERIALIZED VIEW retail.gold.{table}")
    select = sql[sql.index("AS SELECT", start) + len("AS SELECT"): sql.index("\nFROM ", start)]
    bare = re.findall(r"^\s*(\w+),?\s*$", select, re.MULTILINE)
    aliased = re.findall(r"\bAS\s+(\w+)", select)
    return bare + aliased


def test_daily_sales_contract_matches_gold_sql():
    in_contract = [p["name"] for p in _contract("daily_sales.odcs.yaml")["schema"][0]["properties"]]
    assert in_contract == _gold_columns("daily_sales"), "contract and gold_sales.sql disagree on daily_sales columns"


def test_feed_contract_matches_monitor_layout():
    expected = None
    for node in ast.walk(ast.parse(read(ROOT / "notebooks" / "32_daily_monitor.py"))):
        if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", None) == "EXPECTED":
            expected = ast.literal_eval(node.value)
    in_contract = [p["physicalName"] for p in _contract("transactions_feed.odcs.yaml")["schema"][0]["properties"]]
    assert expected and in_contract == expected, "feed contract and the monitor's EXPECTED columns disagree"

