-- Actuarial Loss Development Triangle Mart
-- Uses {{ ref('fct_policy_valuation') }} with ZERO hardcoded DEV_DB or PROD_DB!
-- On feature branch (--target dev)  -> builds DEV_DB.MARTS.V_ACTUARIAL_LOSS_TRIANGLE
-- After PR merge to main (--target prod) -> builds PROD_DB.MARTS.V_ACTUARIAL_LOSS_TRIANGLE

SELECT
    coverage_month AS accident_or_coverage_month,
    ROUND(SUM(CASE WHEN valuation_date = DATE '2026-01-31' THEN incurred_loss ELSE 0 END), 2) AS val_2026_01_31,
    ROUND(SUM(CASE WHEN valuation_date = DATE '2026-02-28' THEN incurred_loss ELSE 0 END), 2) AS val_2026_02_28,
    ROUND(SUM(CASE WHEN valuation_date = DATE '2026-03-31' THEN incurred_loss ELSE 0 END), 2) AS val_2026_03_31,
    ROUND(SUM(CASE WHEN valuation_date = DATE '2026-04-30' THEN incurred_loss ELSE 0 END), 2) AS val_2026_04_30,
    ROUND(SUM(CASE WHEN valuation_date = DATE '2026-04-30' THEN earned_premium ELSE 0 END), 2) AS latest_earned_premium,
    ROUND(
        SUM(CASE WHEN valuation_date = DATE '2026-04-30' THEN incurred_loss ELSE 0 END)
        / NULLIF(SUM(CASE WHEN valuation_date = DATE '2026-04-30' THEN earned_premium ELSE 0 END), 0),
        4
    ) AS latest_loss_ratio
FROM {{ ref('fct_policy_valuation') }}
GROUP BY 1
ORDER BY 1
