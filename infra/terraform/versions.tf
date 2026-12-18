terraform {
  required_version = ">= 1.7" # import blocks with for_each
  required_providers {
    databricks = {
      source  = "databricks/databricks"
      version = "~> 1.0" # exact version recorded in .terraform.lock.hcl (committed)
    }
  }
}

# Runs as the person's CLI login (profile `retail`) for now: granting needs ownership of the parent object, held
# through retail_data_engineers. A separate identity for access changes is in docs/ci_design.md (D040).
# State is local and git-ignored; an enterprise keeps it in a remote, locked backend.
provider "databricks" {
  profile = "retail"
}
