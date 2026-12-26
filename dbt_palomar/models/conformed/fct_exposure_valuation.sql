{{ config(
    materialized='table',
    cluster_by=['valuation_date', 'golden_location_id', 'peril_code']
) }}

WITH latest_state AS (
    -- Step 1: Take the LATEST transaction per (policy, location, peril) as of valuation_date
    -- (Handles downward TIV/limit endorsements AND prevents cancelled policies from sneaking back in!)
    SELECT
        DATE '2026-04-30' AS valuation_date,
        p.golden_policy_id,
        p.golden_location_id,
        p.peril_code,
        p.tiv_amount::NUMBER(18,2)        AS tiv_amount,
        p.limit_amount::NUMBER(18,2)      AS limit_amount,
        p.deductible_amount::NUMBER(18,2) AS deductible_amount,
        p.aal_cat_model::NUMBER(18,2)     AS aal_cat_model,
        p.policy_status
    FROM {{ ref('stg_policy_transactions') }} p
    WHERE p.recorded_ts::DATE <= DATE '2026-04-30'
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY p.golden_policy_id, p.golden_location_id, p.peril_code
        ORDER BY p.recorded_ts DESC, p.txn_id DESC
    ) = 1
)
-- Step 2: Filter to IN_FORCE policies ONLY AFTER resolving latest state
SELECT
    valuation_date,
    golden_policy_id,
    golden_location_id,
    peril_code,
    tiv_amount,
    limit_amount,
    deductible_amount,
    aal_cat_model
FROM latest_state
WHERE policy_status = 'IN_FORCE'
