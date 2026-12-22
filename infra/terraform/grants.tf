# Unity Catalog grants on the `retail` catalog, as code (D040).
#
# Authoritative: each databricks_grants resource owns the WHOLE grant list of its object. A grant made outside
# Terraform shows up in `terraform plan` as drift, and `apply` would remove it. Equally, a grant missing here
# would be revoked on apply: never apply until `plan` shows no unexpected change.
#
# Adopted on 18 Dec from the grants that existed (inventory of direct grants, information_schema excluded).
# Grants go to groups only (D013, D025, D037). The comment beside each object names the script that first made it.
# Objects with no direct grant (most Silver and Bronze tables) are reached through schema grants.

locals {
  catalog_grants = {
    "retail" = { # sql/07, sql/09
      "retail_data_analysts" = ["BROWSE", "USE_CATALOG"]
      "retail_data_owners"   = ["BROWSE", "USE_CATALOG"]
      "retail_data_stewards" = ["BROWSE", "USE_CATALOG"]
    }
  }

  schema_grants = {
    "retail.bronze" = { # sql/07, sql/28
      "retail_data_engineers" = ["SELECT", "USE_SCHEMA"]
      "retail_data_stewards"  = ["SELECT", "USE_SCHEMA"]
    }
    "retail.dq" = { # sql/07, sql/28
      "retail_data_engineers" = ["CREATE_MATERIALIZED_VIEW", "MODIFY", "SELECT", "USE_SCHEMA"]
      "retail_data_owners"    = ["SELECT", "USE_SCHEMA"]
    }
    "retail.gold" = { # sql/07, sql/09, sql/20, sql/28
      "retail_data_analysts"  = ["USE_SCHEMA"]
      "retail_data_engineers" = ["SELECT", "USE_SCHEMA"]
      "retail_data_owners"    = ["SELECT", "USE_SCHEMA"]
      "retail_data_stewards"  = ["SELECT", "USE_SCHEMA"]
    }
    "retail.governance" = { # sql/28
      "pii_readers"        = ["USE_SCHEMA"]
      "retail_data_owners" = ["USE_SCHEMA"]
    }
    "retail.silver" = { # sql/07, sql/28
      "retail_data_engineers" = ["SELECT", "USE_SCHEMA"]
      "retail_data_owners"    = ["SELECT", "USE_SCHEMA"]
      "retail_data_stewards"  = ["SELECT", "USE_SCHEMA"]
    }
  }

  table_grants = {
    "retail.dq.gate_results" = { # sql/24
      "retail_data_stewards" = ["SELECT"]
    }
    "retail.dq.monitor_profile" = { # sql/27
      "retail_data_stewards" = ["SELECT"]
    }
    "retail.dq.monitor_results" = { # sql/27
      "retail_data_stewards" = ["SELECT"]
    }
    "retail.gold.daily_other_lines" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.daily_sales" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.dim_country" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.dim_customer" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.dim_date" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.dim_product" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.fact_sales" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.product_description_alias" = { # sql/20, sql/22 (D025: named grants)
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.gold.sales_metrics" = { # sql/29 (D043): analysts read the governed measures
      "retail_data_analysts" = ["SELECT"]
    }
    "retail.governance.country_access" = { # 18 Dec: owners recertify regional access (AC-02)
      "retail_data_owners" = ["SELECT"]
    }
    "retail.governance.customer_key_map" = { # sql/16 (D010)
      "pii_readers" = ["SELECT"]
    }
  }

  function_grants = {
    "retail.governance.filter_country" = { # sql/28 step 2b (F052)
      "retail_data_engineers" = ["EXECUTE"]
    }
  }
}

resource "databricks_grants" "catalog" {
  for_each = local.catalog_grants
  catalog  = each.key
  dynamic "grant" {
    for_each = each.value
    content {
      principal  = grant.key
      privileges = grant.value
    }
  }
}

resource "databricks_grants" "schema" {
  for_each = local.schema_grants
  schema   = each.key
  dynamic "grant" {
    for_each = each.value
    content {
      principal  = grant.key
      privileges = grant.value
    }
  }
}

resource "databricks_grants" "table" {
  for_each = local.table_grants
  table    = each.key
  dynamic "grant" {
    for_each = each.value
    content {
      principal  = grant.key
      privileges = grant.value
    }
  }
}

resource "databricks_grants" "function" {
  for_each = local.function_grants
  function = each.key
  dynamic "grant" {
    for_each = each.value
    content {
      principal  = grant.key
      privileges = grant.value
    }
  }
}
