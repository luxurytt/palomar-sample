# =============================================================================
# Terraform IaC Reference for Palomar Snowflake Foundation (Step 0)
# Mirrors infra/00_setup_env_rbac.sql for CI/CD-managed infrastructure
# =============================================================================

terraform {
  required_providers {
    snowflake = {
      source  = "Snowflake-Labs/snowflake"
      version = "~> 0.90"
    }
  }
}

provider "snowflake" {
  role = "ACCOUNTADMIN"
}

resource "snowflake_warehouse" "dbt_etl" {
  name           = "WH_DBT_ETL"
  warehouse_size = "xsmall"
  auto_suspend   = 60
  auto_resume    = true
}

resource "snowflake_warehouse" "ml" {
  name           = "WH_ML"
  warehouse_size = "small"
  auto_suspend   = 60
  auto_resume    = true
}

resource "snowflake_database" "envs" {
  for_each = toset(["RAW_DB", "DEV_DB", "STAGE_DB", "PROD_DB", "ML_DB"])
  name     = each.value
}

resource "snowflake_account_role" "roles" {
  for_each = toset(["SVC_DBT_PROD", "ROLE_AI_ENGINEER", "ROLE_ACTUARIAL_READ", "ROLE_AGENT_MCP"])
  name     = each.value
}
