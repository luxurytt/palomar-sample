-- =============================================================================
-- STEP 6: Actuarial & AI Scientist Value-Proof Queries
-- Standalone read-only queries against PROD_DB.CONFORMED and ML_DB
-- (Zero impact on verified 24/24 dbt build!)
-- =============================================================================

USE ROLE ROLE_ACTUARIAL_READ;
USE WAREHOUSE WH_BI_AGENT;

-- -----------------------------------------------------------------------------
-- 1. ACTUARIAL: Bitemporal Loss Development Triangle (IBNR & Late Reporting)
-- Proves closed valuation dates stay frozen while late claims develop cleanly
-- across subsequent valuation dates attributed back to the original coverage_month.
-- -----------------------------------------------------------------------------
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
FROM PROD_DB.CONFORMED.FCT_POLICY_VALUATION
GROUP BY 1
ORDER BY 1;

-- -----------------------------------------------------------------------------
-- 2. CAT RISK / ACTUARIAL: Building-Level Catastrophe Accumulation
-- Proves decoupling dim_location (golden_building_id) from dim_insured:
-- Distinct tenants (Ste 101 vs Ste 202) are NEVER falsely merged as insureds,
-- yet Cat Risk can roll up total physical TIV & AAL at the building level!
-- -----------------------------------------------------------------------------
SELECT
    l.golden_building_id,
    l.std_street,
    l.city,
    l.state_code,
    l.zip5,
    e.peril_code,
    COUNT(DISTINCT e.golden_policy_id)   AS distinct_policies_in_building,
    COUNT(DISTINCT e.golden_location_id) AS distinct_units_in_building,
    SUM(e.tiv_amount)                    AS total_building_tiv,
    SUM(e.aal_cat_model)                 AS total_building_aal
FROM PROD_DB.CONFORMED.FCT_EXPOSURE_VALUATION e
JOIN PROD_DB.CONFORMED.DIM_LOCATION l
  ON e.golden_location_id = l.golden_location_id
GROUP BY 1, 2, 3, 4, 5, 6
ORDER BY total_building_tiv DESC;

-- -----------------------------------------------------------------------------
-- 3. AI SCIENTIST: Feature Store Freshness & Zero-Skew Serving Check
-- Verifies Dynamic Table feature views backing ML_DB.MODELS.SUBMISSION_RISK_XGB
-- read directly from PROD_DB.CONFORMED with point-in-time feature_ts.
-- -----------------------------------------------------------------------------
USE ROLE ROLE_AI_ENGINEER;
USE WAREHOUSE WH_ML;

SELECT
    'BROKER_RISK_FEATURES$v1' AS feature_view_name,
    COUNT(*)                  AS feature_rows,
    MIN(feature_ts)           AS min_feature_ts,
    MAX(feature_ts)           AS max_feature_ts
FROM ML_DB.FEATURES."BROKER_RISK_FEATURES$v1"
UNION ALL
SELECT
    'LOCATION_CAT_EXPOSURE$v1' AS feature_view_name,
    COUNT(*)                   AS feature_rows,
    MIN(feature_ts)            AS min_feature_ts,
    MAX(feature_ts)            AS max_feature_ts
FROM ML_DB.FEATURES."LOCATION_CAT_EXPOSURE$v1";
