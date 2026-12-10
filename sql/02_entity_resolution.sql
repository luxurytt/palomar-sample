-- =============================================================================
-- STEP 2: Hybrid Entity Resolution (Deterministic + Vetoes + Cortex Embed + LLM)
-- Populates PROD_DB.MDM.ENTITY_CROSSWALK for all 5 entities:
--   INSURED, BROKER, LOCATION, POLICY, CLAIM
-- =============================================================================

USE ROLE SVC_DBT_PROD;
USE WAREHOUSE WH_DBT_ETL;
USE DATABASE PROD_DB;
USE SCHEMA MDM;

-- -----------------------------------------------------------------------------
-- 1. Golden Test Set (Used to calibrate Auto-Merge vs HITL thresholds)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE PROD_DB.MDM.GOLDEN_ENTITY_TEST_SET (
    pair_id     STRING,
    entity_type STRING,
    record_a    STRING,
    fein_a      STRING,
    unit_a      STRING,
    record_b    STRING,
    fein_b      STRING,
    unit_b      STRING,
    human_label INTEGER -- 1 = Same Entity, 0 = Different Entity
);

INSERT INTO PROD_DB.MDM.GOLDEN_ENTITY_TEST_SET VALUES
('P1','INSURED','Coastal Bakery LLC, 100 Harbor Blvd, San Diego','95-1112222','Ste 101','Coastal Bakery, 100 Harbor Blvd, San Diego','95-1112222','Ste 101',1),
('P2','INSURED','Coastal Bakery LLC, 100 Harbor Blvd, San Diego','95-1112222','Ste 101','Coastal Marine LLC, 100 Harbor Blvd, San Diego','95-8889999','Ste 202',0), -- Shared-address trap!
('P3','INSURED','Smith Roofing LLC, 300 Congress Ave, Austin','74-1110001','Ste 400','Smith Roofing Inc, 300 Congress Ave, Austin','74-9990009','Ste 400',0), -- Hard FEIN Veto!
('P4','INSURED','Pacific Sun Hotels Inc, 450 Ocean Ave, Santa Monica','95-3334444',NULL,'Pacific Sun Hospitality DBA, 450 Ocean Ave, Santa Monica',NULL,NULL,1), -- Gray-zone LLM match!
('P5','INSURED','Bayview Vineyards LLC, 900 Napa Valley Rd, Napa','94-5551111',NULL,'Bayview Vineyards, 900 Napa Valley Rd, Napa',NULL,NULL,1),
('P6','INSURED','Sierra Timber Builders, 120 Pine Ridge Way, Truckee','91-4445555',NULL,'Sierra Timber, 120 Pine Ridge Way, Truckee',NULL,NULL,1),
('P7','INSURED','Redwood Tech Campus LP, 1500 Sand Hill Rd, Menlo Park','94-6667777','Bldg A','Redwood Tech Campus, 1500 Sand Hill Rd, Menlo Park',NULL,'Bldg A',1),
('P8','INSURED','Catalina Island Ferry Co, 10 Berth Way, Long Beach','95-1239876',NULL,'Catalina Ferry Co, 10 Berth Way, Long Beach',NULL,NULL,1);

-- Shared threshold config used by BOTH Golden Test Set evaluation AND Production Matching
CREATE OR REPLACE TABLE PROD_DB.MDM.MATCH_CONFIG (
    entity_type          STRING,
    auto_merge_threshold NUMBER(5,4),
    llm_hitl_threshold   NUMBER(5,4),
    calibrated_at        TIMESTAMP_NTZ
);

INSERT INTO PROD_DB.MDM.MATCH_CONFIG VALUES
('INSURED', 0.9600, 0.8500, CURRENT_TIMESTAMP());

-- Measure Vector Similarity + Hard Vetoes on Golden Test Set using MATCH_CONFIG
WITH scored AS (
    SELECT
        t.pair_id,
        t.human_label,
        c.auto_merge_threshold,
        c.llm_hitl_threshold,
        CASE
            WHEN t.fein_a IS NOT NULL AND t.fein_b IS NOT NULL AND t.fein_a != t.fein_b THEN 0.0 -- Hard FEIN Veto
            WHEN t.unit_a IS NOT NULL AND t.unit_b IS NOT NULL AND t.unit_a != t.unit_b THEN 0.0 -- Hard Suite Veto
            ELSE VECTOR_COSINE_SIMILARITY(
                AI_EMBED('snowflake-arctic-embed-m-v1.5', t.record_a),
                AI_EMBED('snowflake-arctic-embed-m-v1.5', t.record_b)
            )
        END AS sim_score
    FROM PROD_DB.MDM.GOLDEN_ENTITY_TEST_SET t
    JOIN PROD_DB.MDM.MATCH_CONFIG c ON t.entity_type = c.entity_type
),
eval AS (
    SELECT
        *,
        CASE WHEN sim_score >= auto_merge_threshold THEN 1 ELSE 0 END AS pred_auto_merge,
        CASE WHEN sim_score >= llm_hitl_threshold   THEN 1 ELSE 0 END AS pred_auto_or_llm
    FROM scored
)
SELECT
    COUNT_IF(pred_auto_merge = 1 AND human_label = 1) AS auto_tp,
    COUNT_IF(pred_auto_merge = 1 AND human_label = 0) AS auto_false_merges,
    ROUND(auto_tp / NULLIF(auto_tp + auto_false_merges, 0), 4) AS auto_merge_precision,
    COUNT_IF(pred_auto_or_llm = 1 AND human_label = 1) AS total_caught_tp,
    COUNT_IF(pred_auto_or_llm = 1 AND human_label = 0) AS total_false_merges,
    COUNT_IF(pred_auto_or_llm = 0 AND human_label = 1) AS missed_matches,
    ROUND(total_caught_tp / NULLIF(total_caught_tp + missed_matches, 0), 4) AS overall_recall
FROM eval;

-- -----------------------------------------------------------------------------
-- 2. Unified MDM Entity Crosswalk (All 5 Entities)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE PROD_DB.MDM.ENTITY_CROSSWALK (
    entity_type     STRING        NOT NULL, -- 'INSURED' | 'BROKER' | 'LOCATION' | 'POLICY' | 'CLAIM'
    source_system   STRING        NOT NULL,
    source_id       STRING        NOT NULL,
    golden_id       STRING        NOT NULL,
    match_rule      STRING        NOT NULL,
    match_score     NUMBER(5,4)   NOT NULL,
    reasoning       STRING,
    valid_from      TIMESTAMP_NTZ NOT NULL,
    valid_to        TIMESTAMP_NTZ NOT NULL
)
CLUSTER BY (entity_type, source_system, source_id);

-- A. Resolve POLICY (Normalized policy number across Policy Admin, Bordereaux, TPA)
INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'POLICY',
    source_system,
    policy_number AS source_id,
    'POL-' || REGEXP_REPLACE(policy_number, '[^0-9]', '') AS golden_id,
    'NORM_POL_NUM',
    1.0000,
    'Normalized policy number',
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_POLICY_ADMIN;

INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'POLICY',
    source_system,
    policy_number_raw AS source_id,
    'POL-' || REGEXP_REPLACE(policy_number_raw, '[^0-9]', '') AS golden_id,
    'NORM_POL_NUM_CLEANED',
    0.9900,
    'Stripped spaces/hyphens from TPA feed',
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_TPA_CLAIMS;

-- B. Resolve BROKER (Deterministic NPN from Policy Admin + Alias mapping)
INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'BROKER',
    source_system,
    source_broker_id AS source_id,
    'BRK-' || broker_npn AS golden_id,
    'EXACT_NPN',
    1.0000,
    'Matched via NPN ' || broker_npn,
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_POLICY_ADMIN;

-- C. Resolve LOCATION (Standardized Street + Unit + Lat/Lon)
INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'LOCATION',
    source_system,
    source_location_id AS source_id,
    'LOC-' || SUBSTR(MD5(UPPER(TRIM(street_address)) || '|' || COALESCE(UPPER(TRIM(unit)),'') || '|' || zip5), 1, 8) AS golden_id,
    'USPS_GEOCODE',
    1.0000,
    street_address || COALESCE(' ' || unit, '') || ', ' || city || ' ' || state_code,
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_POLICY_ADMIN;

-- D. Resolve INSURED (Policy Admin authoritative via FEIN -> then Bordereaux & TPA via FEIN + Cortex LLM Judge)
INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'INSURED',
    source_system,
    source_insured_id AS source_id,
    'INS-' || REPLACE(fein, '-', '') AS golden_id,
    'EXACT_FEIN',
    1.0000,
    'Authoritative FEIN ' || fein,
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_POLICY_ADMIN;

-- Match MGA Bordereaux (excluding quarantined rows) against Policy Admin using FEIN OR Cortex Embed/LLM
INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
WITH valid_brd AS (
    SELECT DISTINCT source_system, source_insured_id, insured_name, fein, street_address, unit, zip5
    FROM RAW_DB.INSURANCE.RAW_MGA_BORDEREAU
    WHERE bordereau_row_id NOT IN (SELECT bordereau_row_id FROM RAW_DB.QUARANTINE.BORDEREAU_ERRORS)
),
pa_ref AS (
    SELECT DISTINCT source_insured_id, insured_name, fein, street_address, unit, zip5,
           'INS-' || REPLACE(fein, '-', '') AS golden_id
    FROM RAW_DB.INSURANCE.RAW_POLICY_ADMIN
),
candidates AS (
    SELECT
        b.source_system,
        b.source_insured_id AS source_id,
        p.golden_id,
        b.insured_name AS brd_name,
        p.insured_name AS pa_name,
        b.fein AS brd_fein,
        p.fein AS pa_fein,
        b.unit AS brd_unit,
        p.unit AS pa_unit,
        CASE
            WHEN b.fein IS NOT NULL AND b.fein = p.fein THEN 1.0000
            WHEN b.fein IS NOT NULL AND b.fein != p.fein THEN 0.0000 -- Hard FEIN Veto
            WHEN b.unit IS NOT NULL AND p.unit IS NOT NULL AND b.unit != p.unit THEN 0.0000 -- Hard Suite Veto
            ELSE VECTOR_COSINE_SIMILARITY(
                AI_EMBED('snowflake-arctic-embed-m-v1.5', b.insured_name || ' ' || b.street_address),
                AI_EMBED('snowflake-arctic-embed-m-v1.5', p.insured_name || ' ' || p.street_address)
            )
        END AS sim_score
    FROM valid_brd b
    JOIN pa_ref p ON b.zip5 = p.zip5
    QUALIFY ROW_NUMBER() OVER (PARTITION BY b.source_insured_id ORDER BY sim_score DESC) = 1
)
SELECT
    'INSURED',
    cand.source_system,
    cand.source_id,
    CASE WHEN cand.sim_score >= cfg.llm_hitl_threshold THEN cand.golden_id ELSE 'INS-NEW-' || cand.source_id END,
    CASE
        WHEN cand.brd_fein = cand.pa_fein THEN 'EXACT_FEIN'
        WHEN cand.sim_score >= cfg.auto_merge_threshold THEN 'ADDR_COSINE_AUTO'
        WHEN cand.sim_score >= cfg.llm_hitl_threshold   THEN 'LLM_JUDGE'
        ELSE 'NEW_ENTITY'
    END AS match_rule,
    cand.sim_score::NUMBER(5,4),
    CASE
        WHEN cand.sim_score >= cfg.llm_hitl_threshold AND cand.sim_score < cfg.auto_merge_threshold THEN
            AI_COMPLETE(
                'llama3.1-70b',
                'Compare these two commercial insurance entities and reply in 15 words whether they are the same business: A="' ||
                cand.brd_name || '" vs B="' || cand.pa_name || '"'
            )
        ELSE 'Deterministic / high-confidence vector match'
    END AS reasoning,
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM candidates cand
JOIN PROD_DB.MDM.MATCH_CONFIG cfg ON cfg.entity_type = 'INSURED';

-- E. Resolve TPA Insureds & CLAIMS
INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'INSURED',
    t.source_system,
    t.source_insured_id,
    'INS-' || REPLACE(pa.fein, '-', '') AS golden_id,
    CASE WHEN t.fein_raw = pa.fein THEN 'EXACT_FEIN' ELSE 'POL_LINK_HITL' END,
    CASE WHEN t.fein_raw = pa.fein THEN 1.0000 ELSE 0.9500 END,
    'Resolved via policy ' || t.policy_number_raw,
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_TPA_CLAIMS t
JOIN PROD_DB.MDM.ENTITY_CROSSWALK p
  ON p.entity_type = 'POLICY' AND p.source_id = t.policy_number_raw
JOIN (SELECT DISTINCT policy_number, fein FROM RAW_DB.INSURANCE.RAW_POLICY_ADMIN) pa
  ON 'POL-' || REGEXP_REPLACE(pa.policy_number, '[^0-9]', '') = p.golden_id
QUALIFY ROW_NUMBER() OVER (PARTITION BY t.source_insured_id ORDER BY t.recorded_ts) = 1;

INSERT INTO PROD_DB.MDM.ENTITY_CROSSWALK
SELECT DISTINCT
    'CLAIM',
    source_system,
    source_claim_id,
    'CLM-' || RIGHT(REGEXP_REPLACE(source_claim_id, '[^0-9]', ''), 4) AS golden_id,
    'NORM_CLAIM_NUM',
    1.0000,
    'Normalized TPA claim ID',
    '2026-01-01 00:00:00'::TIMESTAMP_NTZ,
    '9999-12-31 23:59:59'::TIMESTAMP_NTZ
FROM RAW_DB.INSURANCE.RAW_TPA_CLAIMS;

-- Inspect Crosswalk Counts across all 5 Golden Entities
SELECT entity_type, match_rule, COUNT(*) AS mappings
FROM PROD_DB.MDM.ENTITY_CROSSWALK
WHERE valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
GROUP BY 1, 2
ORDER BY 1, 2;
