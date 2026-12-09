-- Step 6: Foundation Value & KPI View (Entity Coverage, Data Quality, Adoption)
SELECT
    (SELECT COUNT(DISTINCT source_id) FROM {{ source('mdm', 'ENTITY_CROSSWALK') }} WHERE valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ) AS total_resolved_source_ids,
    (SELECT COUNT(DISTINCT golden_id) FROM {{ source('mdm', 'ENTITY_CROSSWALK') }} WHERE valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ) AS total_golden_entities,
    (SELECT COUNT(*) FROM RAW_DB.QUARANTINE.BORDEREAU_ERRORS) AS quarantined_bad_partner_rows,
    (SELECT SUM(written_premium) FROM {{ ref('fct_policy_valuation') }} WHERE valuation_date = '2026-04-30') AS reconciled_written_premium,
    (SELECT SUM(incurred_loss) FROM {{ ref('fct_policy_valuation') }} WHERE valuation_date = '2026-04-30') AS reconciled_incurred_loss
