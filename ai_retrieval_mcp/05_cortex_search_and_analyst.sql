-- =============================================================================
-- STEP 5: Unstructured Extraction + Cortex Search (RAG) + Semantic YAML Stage
-- =============================================================================

USE ROLE ROLE_AI_ENGINEER;
USE WAREHOUSE WH_ML;
USE DATABASE ML_DB;
USE SCHEMA RETRIEVAL;

-- 1. Unstructured PDF Loss Run -> Structured JSON Extraction via Cortex LLM
CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.EXTRACTED_LOSS_RUNS AS
SELECT
    doc_id,
    policy_number,
    insured_name,
    SNOWFLAKE.CORTEX.COMPLETE(
        'llama3.1-70b',
        'Extract prior claims from this loss run as a JSON object with keys: ' ||
        '{"claim_count": int, "summary_total_incurred": number, "perils": [string]}. ' ||
        'Return ONLY valid JSON. Text: ' || doc_text
    ) AS extracted_json,
    doc_text
FROM RAW_DB.INSURANCE.RAW_UNSTRUCTURED_DOCS
WHERE doc_type = 'LOSS_RUN_PDF';

-- 2. Create Managed Cortex Search Service (Hybrid Vector + Keyword RAG)
CREATE OR REPLACE CORTEX SEARCH SERVICE ML_DB.RETRIEVAL.PALOMAR_DOCS_SEARCH
  ON doc_text
  ATTRIBUTES doc_type, policy_number, insured_name
  WAREHOUSE = WH_BI_AGENT
  TARGET_LAG = '1 day'
AS (
    SELECT doc_id, doc_type, policy_number, insured_name, doc_text, created_at
    FROM RAW_DB.INSURANCE.RAW_UNSTRUCTURED_DOCS
);

-- Test Hybrid Search Query:
SELECT PARSE_JSON(
    SNOWFLAKE.CORTEX.SEARCH_PREVIEW(
        'ML_DB.RETRIEVAL.PALOMAR_DOCS_SEARCH',
        '{"query": "coastal wind exclusion and hurricane deductible", "columns": ["doc_id", "policy_number", "doc_type", "doc_text"], "limit": 3}'
    )
) AS rag_results;

-- 3. Stage for Cortex Analyst Semantic YAML (Upload ai_retrieval_mcp/palomar_underwriting.yaml here)
CREATE OR REPLACE STAGE ML_DB.RETRIEVAL.SEMANTIC_MODELS
  DIRECTORY = (ENABLE = TRUE);
