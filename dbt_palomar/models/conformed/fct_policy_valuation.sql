{{ config(
    materialized='incremental',
    unique_key=['valuation_date', 'coverage_month', 'golden_policy_id'],
    cluster_by=['valuation_date', 'golden_policy_id'],
    on_schema_change='fail'
) }}

WITH valuation_dates AS (
    SELECT DATE '2026-01-31' AS valuation_date UNION ALL
    SELECT DATE '2026-02-28' AS valuation_date UNION ALL
    SELECT DATE '2026-03-31' AS valuation_date UNION ALL
    SELECT DATE '2026-04-30' AS valuation_date
),
coverage_months AS (
    SELECT DATE '2026-01-01' AS coverage_month UNION ALL
    SELECT DATE '2026-02-01' AS coverage_month UNION ALL
    SELECT DATE '2026-03-01' AS coverage_month UNION ALL
    SELECT DATE '2026-04-01' AS coverage_month
),
policy_dim_lookup AS (
    SELECT
        golden_policy_id,
        MAX(golden_insured_id) AS golden_insured_id,
        MAX(golden_broker_id)  AS golden_broker_id
    FROM {{ ref('stg_policy_transactions') }}
    GROUP BY 1
),
written_agg AS (
    -- Written premium is booked in the transaction's effective_date month (ties 100% to GL!)
    SELECT
        d.valuation_date,
        DATE_TRUNC('MONTH', p.effective_date)::DATE AS coverage_month,
        p.golden_policy_id,
        SUM(p.written_premium_delta) AS written_premium
    FROM valuation_dates d
    JOIN {{ ref('stg_policy_transactions') }} p
      ON p.recorded_ts::DATE <= d.valuation_date
    GROUP BY 1, 2, 3
),
earned_agg AS (
    -- Explodes each policy across every active elapsed coverage_month up to valuation_date / expiration_date!
    -- Ensures Feb/Mar/Apr claims match real monthly earned premium for accurate accident-month Loss Ratios.
    SELECT
        d.valuation_date,
        m.coverage_month,
        p.golden_policy_id,
        SUM(p.earned_premium_delta) AS earned_premium
    FROM valuation_dates d
    JOIN coverage_months m
      ON m.coverage_month <= DATE_TRUNC('MONTH', d.valuation_date)::DATE
    JOIN {{ ref('stg_policy_transactions') }} p
      ON p.recorded_ts::DATE <= d.valuation_date
     AND m.coverage_month >= DATE_TRUNC('MONTH', p.effective_date)::DATE
     AND m.coverage_month <= DATE_TRUNC('MONTH', LEAST(d.valuation_date, p.expiration_date))::DATE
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
      ON c.recorded_ts::DATE <= d.valuation_date
    GROUP BY 1, 2, 3
),
policy_combined AS (
    SELECT
        COALESCE(w.valuation_date, e.valuation_date)     AS valuation_date,
        COALESCE(w.coverage_month, e.coverage_month)     AS coverage_month,
        COALESCE(w.golden_policy_id, e.golden_policy_id) AS golden_policy_id,
        COALESCE(w.written_premium, 0)                   AS written_premium,
        COALESCE(e.earned_premium, 0)                    AS earned_premium
    FROM written_agg w
    FULL OUTER JOIN earned_agg e
      ON w.valuation_date   = e.valuation_date
     AND w.coverage_month   = e.coverage_month
     AND w.golden_policy_id = e.golden_policy_id
)
SELECT
    COALESCE(p.valuation_date, c.valuation_date)     AS valuation_date,
    COALESCE(p.coverage_month, c.coverage_month)     AS coverage_month,
    COALESCE(p.golden_policy_id, c.golden_policy_id) AS golden_policy_id,
    dl.golden_insured_id,
    dl.golden_broker_id,
    COALESCE(p.written_premium, 0)::NUMBER(18,2)     AS written_premium,
    COALESCE(p.earned_premium, 0)::NUMBER(18,2)      AS earned_premium,
    COALESCE(c.incurred_loss, 0)::NUMBER(18,2)       AS incurred_loss
FROM policy_combined p
FULL OUTER JOIN claim_agg c
  ON p.valuation_date   = c.valuation_date
 AND p.coverage_month   = c.coverage_month
 AND p.golden_policy_id = c.golden_policy_id
JOIN policy_dim_lookup dl
  ON COALESCE(p.golden_policy_id, c.golden_policy_id) = dl.golden_policy_id
