# Azure Synapse → ADF → ADLS Gen2 → Snowflake Coexistence Pattern

This folder demonstrates a **zero-disruption ("Strangler-Fig") coexistence pattern** for evolving an existing **Microsoft Azure (Synapse + ADF + ADLS Gen2)** stack into **Snowflake on Azure** without breaking legacy reporting:

```text
Azure Synapse (Existing Reporting — Untouched)
       │
       ▼  ADF Pipeline (7-day rolling lookback for late endorsements)
ADLS Gen2 (Parquet files in same Azure region — $0 egress)
       │
       ▼  Azure Event Grid → Snowflake Snowpipe (Auto-ingest ~1 min)
Snowflake RAW_DB → MDM Entity Crosswalk → dbt Bitemporal Star Schema → Feature Store / Cortex
       │
       ▼  Nightly Dual-Run Reconciliation ($0.00 variance vs. Synapse control totals)
Gradual Domain-by-Domain Cutover & Legacy Retirement
```

## Files
1. `adf_synapse_to_snowflake_pipeline.json` — Azure Data Factory pipeline JSON exporting incremental Synapse transactions (with a 7-day rolling lookback) to ADLS Gen2 Parquet + logging Synapse control totals.
2. `snowflake_adls_snowpipe_setup.sql` — Snowflake Azure Storage Integration, Event Grid Notification Integration, External Stage, Snowpipe (`MATCH_BY_COLUMN_NAME`), and Dual-Run SOX Reconciliation query.
