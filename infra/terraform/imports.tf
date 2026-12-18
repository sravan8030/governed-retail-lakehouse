# Adopt the grants that already exist (18 Dec), instead of creating them: the same idea as `bundle deployment bind`.
# Importing an object that is already in state does nothing, so these blocks can stay.

import {
  for_each = local.catalog_grants
  to       = databricks_grants.catalog[each.key]
  id       = "catalog/${each.key}"
}

import {
  for_each = local.schema_grants
  to       = databricks_grants.schema[each.key]
  id       = "schema/${each.key}"
}

import {
  for_each = local.table_grants
  to       = databricks_grants.table[each.key]
  id       = "table/${each.key}"
}

import {
  for_each = local.function_grants
  to       = databricks_grants.function[each.key]
  id       = "function/${each.key}"
}
