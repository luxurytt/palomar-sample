{{ config(
    materialized='incremental',
    unique_key=['valuation_date', 'coverage_month', 'golden_policy_id'],
    cluster_by=['valuation_date', 'golden_policy_id'],
    on_schema_change='fail'
) }}

WITH valuation_dates AS (
    SELECT DATE '2026-01-31' AS valuation_date UNION ALL
    SELECT DATE '2026-02-28' UNION ALL
    SELECT DATE '2026-03-31' UNION ALL
    SELECT DATE '2026-04-30'
),
policy_agg AS (
    SELECT
        d.valuation_date,
        DATE_TRUNC('MONTH', p.effective_date)::DATE AS coverage_month,
        p.golden_policy_id,
        MAX(p.golden_insured_id) AS golden_insured_id,
        MAX(p.golden_broker_id)  AS golden_broker_id,
        SUM(p.written_premium_delta) AS written_premium,
        SUM(p.earned_premium_delta)  AS earned_premium
    FROM valuation_dates d
    JOIN {{ ref('stg_policy_transactions') }} p
      ON p.recorded_ts <= d.valuation_date
    GROUP BY 1, 2, 3
),
claim_agg AS (
    SELECT
        d.valuation_date,
        DATE_TRUNC('MONTH', c.accident_date)::DATE AS coverage_month,
        c.golden_policy_id,
        SUM(c.incurred_loss_delta) AS incurred_loss
    FROM valuation_dates d
    JOIN {{ ref('stg_claim_transactions') }} c
      ON c.recorded_ts <= d.valuation_date
    GROUP BY 1, 2, 3
)
SELECT
    p.valuation_date,
    p.coverage_month,
    p.golden_policy_id,
    p.golden_insured_id,
    p.golden_broker_id,
    p.written_premium::NUMBER(18,2) AS written_premium,
    p.earned_premium::NUMBER(18,2)  AS earned_premium,
    COALESCE(c.incurred_loss, 0)::NUMBER(18,2) AS incurred_loss
FROM policy_agg p
LEFT JOIN claim_agg c
  ON p.valuation_date   = c.valuation_date
 AND p.coverage_month   = c.coverage_month
 AND p.golden_policy_id = c.golden_policy_id
