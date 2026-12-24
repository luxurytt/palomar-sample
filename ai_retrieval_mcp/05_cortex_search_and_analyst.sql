-- =============================================================================
-- STEP 5: 3-Tier Unstructured Pipeline (Tier 1 Stage -> Tier 2 Structured JSON
--         + Confidence/HITL Gate -> Tier 3 Chunked Hybrid Cortex Search RAG)
--         + Semantic Layer Stage
-- =============================================================================

USE ROLE ROLE_AI_ENGINEER;
USE WAREHOUSE WH_ML;
USE DATABASE ML_DB;
USE SCHEMA RETRIEVAL;

-- -----------------------------------------------------------------------------
-- TIER 1: Raw Unstructured PDF Landing Stage (Cold Archive / Immutable Files)
-- Upload real multi-page PDFs (ACORDs, Loss Runs, Policy Wordings) here.
-- -----------------------------------------------------------------------------
CREATE STAGE IF NOT EXISTS ML_DB.RETRIEVAL.RAW_PDF_STAGE
  DIRECTORY = (ENABLE = TRUE)
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  COMMENT = 'Tier 1 raw PDF landing stage for PARSE_DOCUMENT ingestion';

-- -----------------------------------------------------------------------------
-- TIER 2: High-Value / High-Volume Forms (Loss Runs) -> Structured JSON Table
--         with Schema Validation & Confidence-Based HITL Quarantine Queue
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.EXTRACTED_LOSS_RUNS_RAW AS
SELECT
    doc_id,
    policy_number,
    insured_name,
    1 AS page_number,
    AI_COMPLETE(
        model => 'llama3.1-70b',
        prompt => 'Extract prior claims from this loss run. Set confidence_score between 0.0 and 1.0 based on extraction clarity. Text: ' || doc_text,
        response_format => {
            'type': 'json',
            'schema': {
                'type': 'object',
                'properties': {
                    'claim_count':            {'type': 'integer'},
                    'summary_total_incurred': {'type': 'number'},
                    'perils':                 {'type': 'array', 'items': {'type': 'string'}},
                    'confidence_score':       {'type': 'number'}
                },
                'required': ['claim_count', 'summary_total_incurred', 'perils', 'confidence_score']
            }
        }
    ) AS raw_llm_output,
    doc_text
FROM RAW_DB.INSURANCE.RAW_UNSTRUCTURED_DOCS
WHERE doc_type = 'LOSS_RUN_PDF';

-- Schema Validation + Confidence Gate (>= 0.90 -> Governed SQL Table for Exact Math)
CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.EXTRACTED_LOSS_RUNS AS
WITH parsed AS (
    SELECT
        doc_id,
        policy_number,
        insured_name,
        page_number,
        TRY_PARSE_JSON(REGEXP_SUBSTR(raw_llm_output::STRING, '\\{[\\s\\S]*\\}')) AS j,
        raw_llm_output,
        doc_text
    FROM ML_DB.RETRIEVAL.EXTRACTED_LOSS_RUNS_RAW
)
SELECT
    doc_id,
    policy_number,
    insured_name,
    page_number,
    j:claim_count::INT                AS claim_count,
    j:summary_total_incurred::NUMBER(18,2) AS summary_total_incurred,
    j:perils                          AS perils,
    j:confidence_score::FLOAT         AS confidence_score,
    CURRENT_TIMESTAMP()               AS extracted_at
FROM parsed
WHERE j IS NOT NULL
  AND j:claim_count::INT >= 0
  AND j:summary_total_incurred::NUMBER(18,2) >= 0
  AND COALESCE(j:confidence_score::FLOAT, 0) >= 0.90;

-- Human-in-the-Loop (HITL) Queue: Catches invalid JSON, negative values, or confidence < 0.90
CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.EXTRACTION_HITL_QUEUE AS
WITH parsed AS (
    SELECT
        doc_id,
        policy_number,
        insured_name,
        page_number,
        TRY_PARSE_JSON(REGEXP_SUBSTR(raw_llm_output::STRING, '\\{[\\s\\S]*\\}')) AS j,
        raw_llm_output
    FROM ML_DB.RETRIEVAL.EXTRACTED_LOSS_RUNS_RAW
)
SELECT
    doc_id,
    policy_number,
    insured_name,
    page_number,
    CASE
        WHEN j IS NULL THEN 'INVALID_JSON_SCHEMA'
        WHEN COALESCE(j:confidence_score::FLOAT, 0) < 0.90 THEN 'LOW_CONFIDENCE_REVIEW'
        ELSE 'DOMAIN_RULE_VIOLATION'
    END AS review_reason,
    raw_llm_output,
    CURRENT_TIMESTAMP() AS queued_at
FROM parsed
WHERE j IS NULL
   OR j:claim_count::INT < 0
   OR j:summary_total_incurred::NUMBER(18,2) < 0
   OR COALESCE(j:confidence_score::FLOAT, 0) < 0.90;

-- -----------------------------------------------------------------------------
-- TIER 3: Narrative Docs -> Chunked Table (with page_number) + Cortex Search RAG
-- -----------------------------------------------------------------------------
-- 3A. Runs immediately on PoC sample docs using overlapping ~500-token chunks:
CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.POLICY_DOC_CHUNKS AS
SELECT
    d.doc_id,
    d.doc_type,
    d.policy_number,
    d.insured_name,
    1 AS page_number,
    c.index AS chunk_id,
    c.value::STRING AS chunk_text,
    d.created_at
FROM RAW_DB.INSURANCE.RAW_UNSTRUCTURED_DOCS d,
LATERAL FLATTEN(
    input => SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(
        d.doc_text, 'markdown', 1500, 200
    )
) c;

-- 3B. Production 50-Page PDF Pattern (Run after uploading PDFs to @RAW_PDF_STAGE):
/*
INSERT INTO ML_DB.RETRIEVAL.POLICY_DOC_CHUNKS
WITH parsed_pages AS (
    SELECT
        RELATIVE_PATH AS doc_id,
        'POLICY_WORDING' AS doc_type,
        SPLIT_PART(RELATIVE_PATH, '_', 1) AS policy_number,
        'UNKNOWN' AS insured_name,
        p.value:index::INT + 1 AS page_number,
        p.value:content::STRING AS page_text,
        CURRENT_TIMESTAMP() AS created_at
    FROM DIRECTORY(@ML_DB.RETRIEVAL.RAW_PDF_STAGE),
    LATERAL FLATTEN(
        input => SNOWFLAKE.CORTEX.PARSE_DOCUMENT(
            @ML_DB.RETRIEVAL.RAW_PDF_STAGE,
            RELATIVE_PATH,
            {'mode': 'LAYOUT', 'page_split': TRUE}
        ):pages
    ) p
)
SELECT
    doc_id, doc_type, policy_number, insured_name, page_number,
    c.index AS chunk_id,
    c.value::STRING AS chunk_text,
    created_at
FROM parsed_pages,
LATERAL FLATTEN(
    input => SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(page_text, 'markdown', 1500, 200)
) c;
*/

-- 3C. Managed Cortex Search Service (Hybrid Vector + BM25 Keyword + Reranker)
CREATE OR REPLACE CORTEX SEARCH SERVICE ML_DB.RETRIEVAL.PALOMAR_DOCS_SEARCH
  ON chunk_text
  ATTRIBUTES doc_type, policy_number, insured_name, page_number
  WAREHOUSE = WH_ML
  TARGET_LAG = '1 day'
AS (
    SELECT doc_id, doc_type, policy_number, insured_name, page_number, chunk_id, chunk_text, created_at
    FROM ML_DB.RETRIEVAL.POLICY_DOC_CHUNKS
);

-- Test 1: Unfiltered Hybrid Search across all docs
SELECT PARSE_JSON(
    SNOWFLAKE.CORTEX.SEARCH_PREVIEW(
        'ML_DB.RETRIEVAL.PALOMAR_DOCS_SEARCH',
        '{"query": "coastal wind exclusion and hurricane deductible", "columns": ["doc_id", "policy_number", "page_number", "doc_type", "chunk_text"], "limit": 3}'
    )
) AS rag_results;

-- Test 2: Hard Metadata Filter FIRST (policy_number) -> Hybrid Vector + BM25 Search
SELECT PARSE_JSON(
    SNOWFLAKE.CORTEX.SEARCH_PREVIEW(
        'ML_DB.RETRIEVAL.PALOMAR_DOCS_SEARCH',
        '{"query": "coastal wind exclusion and hurricane deductible", "columns": ["doc_id", "policy_number", "page_number", "chunk_text"], "filter": {"@eq": {"policy_number": "POL-202600100"}}, "limit": 3}'
    )
) AS filtered_rag_results;

-- -----------------------------------------------------------------------------
-- 4. Stage for Cortex Analyst Semantic YAML (Upload palomar_underwriting.yaml)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE STAGE ML_DB.RETRIEVAL.SEMANTIC_MODELS
  DIRECTORY = (ENABLE = TRUE);
