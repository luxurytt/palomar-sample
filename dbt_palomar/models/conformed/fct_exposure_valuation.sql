{{ config(
    materialized='table',
    cluster_by=['valuation_date', 'golden_location_id', 'peril_code']
) }}

SELECT
    DATE '2026-04-30' AS valuation_date,
    p.golden_policy_id,
    p.golden_location_id,
    p.peril_code,
    MAX(p.tiv_amount)::NUMBER(18,2)        AS tiv_amount,
    MAX(p.limit_amount)::NUMBER(18,2)      AS limit_amount,
    MAX(p.deductible_amount)::NUMBER(18,2) AS deductible_amount,
    MAX(p.aal_cat_model)::NUMBER(18,2)     AS aal_cat_model
FROM {{ ref('stg_policy_transactions') }} p
WHERE p.policy_status = 'IN_FORCE'
GROUP BY 1, 2, 3, 4
