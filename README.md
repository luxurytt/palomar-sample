# Palomar AI/ML Data Foundation (End-to-End Snowflake + dbt + Cortex PoC)

A production-pattern, end-to-end reference implementation of a **Bitemporal Insurance Data Foundation & AI/ML Platform** on **Snowflake**, built for P&C specialty insurance (*Submission → Policy → Location/Exposure → Claim*).

## Architecture
1. **Infrastructure & Governance (`infra/`):** Separated `RAW_DB`, `DEV_DB`, `STAGE_DB`, `PROD_DB`, `ML_DB` environments, workload-isolated Virtual Warehouses + FinOps Resource Monitors, SOX RBAC (`SVC_DBT_PROD`, `ROLE_ACTUARIAL_READ`, `ROLE_AGENT_MCP`), and **Tag-Based PII Masking**.
2. **External Data Contracts (`contracts/` & `sql/01_sample_data_20rows.sql`):** 20-row trap-rich P&C datasets (future/backdated policies, late-reported claims for IBNR/Loss Triangles, fan-out cases, shared-address false-merge traps, missing FEINs) + MGA bordereau quarantine validation.
3. **Hybrid Entity Resolution (`sql/02_entity_resolution.sql`):** Resolves 5 `golden_id`s (`INSURED`, `BROKER`, `LOCATION`, `POLICY`, `CLAIM`) using Deterministic keys + Hard Vetoes + `CORTEX.EMBED_TEXT_768` + `CORTEX.COMPLETE('llama3.1-70b')` gray-zone judge + non-destructive `mdm.entity_crosswalk` + Golden Test Set Precision/Recall.
4. **Conformed Bitemporal Star Schema (`dbt_palomar/`):** `dbt Core` models (`stg_` → `dbt snapshot` SCD2 → fan-out-safe `fct_policy_valuation` & `fct_exposure_valuation`) with `schema.yml` contracts, `unique`/`relationships` tests, and `$0.00` GL reconciliation assertions.
5. **Snowflake Feature Store & Model Registry (`notebooks/`):** `BROKER_RISK_FEATURES` and geospatial `LOCATION_CAT_EXPOSURE` (`ST_DISTANCE`) Dynamic Tables, leak-free `ASOF JOIN` training datasets, and `XGBClassifier` logged to **Snowflake Model Registry** (`PROD` alias) with full lineage.
6. **Retrieval, Semantic Layer & Governed MCP (`ai_retrieval_mcp/`):** PDF loss-run extraction via `CORTEX.COMPLETE`, `CORTEX SEARCH` RAG service, `Cortex Analyst` Semantic YAML, and a governed `fastmcp` server running under `ROLE_AGENT_MCP`.

## Quick Start Order
1. Run `infra/00_setup_env_rbac.sql` in Snowsight (as `ACCOUNTADMIN`).
2. Run `sql/01_sample_data_20rows.sql` to populate `RAW_DB` + `quarantine_bordereaux`.
3. Run `sql/02_entity_resolution.sql` to populate `PROD_DB.MDM.ENTITY_CROSSWALK` and measure Precision/Recall.
4. Configure `~/.dbt/profiles.yml` and run `cd dbt_palomar && dbt deps && dbt snapshot && dbt build --target prod`.
5. Run `notebooks/04_feature_store_model_registry.py` in a Snowflake Notebook.
6. Run `ai_retrieval_mcp/05_cortex_search_and_analyst.sql` and start `ai_retrieval_mcp/mcp_server.py`.
