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
