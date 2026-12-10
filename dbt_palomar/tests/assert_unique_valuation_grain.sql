-- Native SQL composite uniqueness test (zero external package dependency!)
-- Must return 0 rows: enforces (valuation_date, coverage_month, golden_policy_id) uniqueness
SELECT
    valuation_date,
    coverage_month,
    golden_policy_id,
    COUNT(*) AS row_cnt
FROM {{ ref('fct_policy_valuation') }}
GROUP BY 1, 2, 3
HAVING COUNT(*) > 1
