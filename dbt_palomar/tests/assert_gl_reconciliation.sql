-- SOX Financial Control-Total Reconciliation Test (Written Premium AND Incurred Loss)
-- Must return 0 rows ($0.00 variance between RAW sources and FCT_POLICY_VALUATION as of 2026-04-30)

WITH raw_prem AS (
    SELECT SUM(written_premium_delta) AS raw_written
    FROM {{ source('raw_insurance', 'RAW_POLICY_ADMIN') }}
    WHERE recorded_ts::DATE <= DATE '2026-04-30'
),
raw_clm AS (
    SELECT SUM(incurred_loss_delta) AS raw_incurred
    FROM {{ source('raw_insurance', 'RAW_TPA_CLAIMS') }}
    WHERE recorded_ts::DATE <= DATE '2026-04-30'
),
val_tot AS (
    SELECT
        SUM(written_premium) AS val_written,
        SUM(incurred_loss)   AS val_incurred
    FROM {{ ref('fct_policy_valuation') }}
    WHERE valuation_date = DATE '2026-04-30'
)
SELECT
    raw_prem.raw_written,
    val_tot.val_written,
    raw_clm.raw_incurred,
    val_tot.val_incurred
FROM raw_prem, raw_clm, val_tot
WHERE ABS(raw_prem.raw_written  - val_tot.val_written)  > 0.00
   OR ABS(raw_clm.raw_incurred  - val_tot.val_incurred) > 0.00
