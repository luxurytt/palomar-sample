-- =============================================================================
-- Azure ADLS Gen2 -> Snowflake Snowpipe Coexistence Setup (Reference Pattern)
-- Runs on Snowflake on Azure (same Azure region = zero egress fees!)
-- =============================================================================

USE ROLE ACCOUNTADMIN;

-- 1. Secure Storage Integration to Azure ADLS Gen2 (No hardcoded SAS keys!)
CREATE OR REPLACE STORAGE INTEGRATION AZURE_ADLS_PALOMAR_INT
  TYPE = EXTERNAL_STAGE
  STORAGE_PROVIDER = 'AZURE'
  ENABLED = TRUE
  AZURE_TENANT_ID = '<PALOMAR_AZURE_TENANT_ID>'
  STORAGE_ALLOWED_LOCATIONS = ('azure://palomardatalake.blob.core.windows.net/raw/synapse/');

-- 2. Notification Integration for Azure Event Grid (Auto-triggers Snowpipe on Parquet drop)
CREATE OR REPLACE NOTIFICATION INTEGRATION AZURE_EVENTGRID_PALOMAR_INT
  ENABLED = TRUE
  TYPE = QUEUE
  NOTIFICATION_PROVIDER = AZURE_STORAGE_QUEUE
  AZURE_STORAGE_QUEUE_PRIMARY_URI = 'https://palomardatalake.queue.core.windows.net/snowpipe-events'
  AZURE_TENANT_ID = '<PALOMAR_AZURE_TENANT_ID>';

-- 3. External Stage pointing directly at ADF's ADLS Gen2 Parquet output folder
CREATE OR REPLACE STAGE RAW_DB.INSURANCE.STG_ADLS_SYNAPSE_POLICY
  STORAGE_INTEGRATION = AZURE_ADLS_PALOMAR_INT
  URL = 'azure://palomardatalake.blob.core.windows.net/raw/synapse/policy_transactions/'
  FILE_FORMAT = (TYPE = 'PARQUET');

-- 4. Snowpipe: Auto-ingests new Parquet files dropped by ADF within ~1 minute
CREATE OR REPLACE PIPE RAW_DB.INSURANCE.PIPE_SYNAPSE_POLICY_ADMIN
  AUTO_INGEST = TRUE
  INTEGRATION = 'AZURE_EVENTGRID_PALOMAR_INT'
AS
COPY INTO RAW_DB.INSURANCE.RAW_POLICY_ADMIN
FROM @RAW_DB.INSURANCE.STG_ADLS_SYNAPSE_POLICY
MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE;

-- 5. Dual-Run SOX Reconciliation Query (Synapse Control Totals vs. Snowflake Conformed)
-- Ensures $0.00 variance during Phase 2 coexistence before retiring legacy Synapse tables
SELECT
    s.batch_date,
    s.synapse_written_premium,
    f.snowflake_written_premium,
    (f.snowflake_written_premium - s.synapse_written_premium) AS variance_dollars,
    CASE WHEN ABS(f.snowflake_written_premium - s.synapse_written_premium) = 0
         THEN 'RECONCILED_OK' ELSE 'MISMATCH_ALERT' END AS sox_status
FROM RAW_DB.INSURANCE.SYNAPSE_CONTROL_TOTALS s
JOIN (
    SELECT DATE '2026-04-30' AS batch_date, SUM(written_premium) AS snowflake_written_premium
    FROM PROD_DB.CONFORMED.FCT_POLICY_VALUATION
    WHERE valuation_date = '2026-04-30'
) f ON s.batch_date = f.batch_date;
