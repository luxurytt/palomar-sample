-- SOX Financial Control-Total Reconciliation Test
-- Must return 0 rows ($0.00 variance between RAW_POLICY_ADMIN and FCT_POLICY_VALUATION as of 2026-04-30)

WITH raw_tot AS (
    SELECT SUM(written_premium_delta) AS raw_written
    FROM {{ source('raw_insurance', 'RAW_POLICY_ADMIN') }}
    WHERE recorded_ts <= '2026-04-30'
),
val_tot AS (
    SELECT SUM(written_premium) AS val_written
    FROM {{ ref('fct_policy_valuation') }}
    WHERE valuation_date = '2026-04-30'
)
SELECT raw_tot.raw_written, val_tot.val_written
FROM raw_tot, val_tot
WHERE ABS(raw_tot.raw_written - val_tot.val_written) > 0.00
