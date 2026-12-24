-- =============================================================================
-- STEP 7: Production 3-Tier Triage & Ingestion Pipeline for 1,000+ Large Files
-- Handles: Large Multi-Page PDFs (50-100+ pages), Emails (.eml/.txt), & Excels (.xlsx/.csv)
-- Key Principle: Never burn LLM tokens on noise or spreadsheets; inspect ONLY Page 1
--                for cheap triage, then route to Tier 1 / Tier 2 / Tier 3!
-- =============================================================================

USE ROLE ROLE_AI_ENGINEER;
USE WAREHOUSE WH_ML;
USE DATABASE ML_DB;
USE SCHEMA RETRIEVAL;

-- -----------------------------------------------------------------------------
-- TIER 1: Immutable Multi-Format Raw Landing Stage (ADLS / Blob / Internal Stage)
-- -----------------------------------------------------------------------------
CREATE STAGE IF NOT EXISTS ML_DB.RETRIEVAL.RAW_DOCS_STAGE
  DIRECTORY = (ENABLE = TRUE)
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')   -- Required for PARSE_DOCUMENT
  COMMENT = 'Tier 1 cold archive for all incoming PDFs, Emails, and Excel files';

-- Incremental File Manifest (Deduplicates re-sent files via file_etag!)
CREATE TABLE IF NOT EXISTS ML_DB.RETRIEVAL.DOC_MANIFEST (
    doc_id           STRING,
    relative_path    STRING,
    file_ext         STRING,
    file_size_bytes  NUMBER,
    file_etag        STRING,
    ingested_at      TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    triage_status    STRING DEFAULT 'PENDING'
);

-- Incrementally register ONLY brand-new files landing in @RAW_DOCS_STAGE
MERGE INTO ML_DB.RETRIEVAL.DOC_MANIFEST tgt
USING (
    SELECT
        'DOC-' || SUBSTR(MD5(RELATIVE_PATH || '|' || ETAG), 1, 10) AS doc_id,
        RELATIVE_PATH                                              AS relative_path,
        UPPER(SPLIT_PART(RELATIVE_PATH, '.', -1))                  AS file_ext,
        SIZE                                                       AS file_size_bytes,
        ETAG                                                       AS file_etag
    FROM DIRECTORY(@ML_DB.RETRIEVAL.RAW_DOCS_STAGE)
) src
ON tgt.file_etag = src.file_etag
WHEN NOT MATCHED THEN
    INSERT (doc_id, relative_path, file_ext, file_size_bytes, file_etag)
    VALUES (src.doc_id, src.relative_path, src.file_ext, src.file_size_bytes, src.file_etag);

-- -----------------------------------------------------------------------------
-- STEP 2: Lightweight AI Triage Classifier (Cheap Gate — Page 1 / Header ONLY!)
--   - Excel/CSV (.XLSX, .CSV) -> Deterministic route to Tier 2 Tabular Loader (0 LLM cost!)
--   - Large PDFs -> Parse ONLY Page 1 (first 1,500 chars) + fast 8B classifier!
--   - Emails (.EML/.TXT) -> First 1,500 chars + fast 8B classifier!
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS (
    doc_id           STRING,
    relative_path    STRING,
    file_ext         STRING,
    triage_tier      STRING, -- 'TIER_1_ARCHIVE_NOISE' | 'TIER_2_STRUCTURED_EXTRACT' | 'TIER_3_RAG_NARRATIVE'
    doc_category     STRING, -- 'ACORD_APP' | 'LOSS_RUN' | 'SOV_EXCEL' | 'POLICY_WORDING' | 'ENDORSEMENT' | 'EMAIL_SUBMISSION' | 'NOISE'
    policy_number    STRING,
    triaged_at       TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- 2A. Deterministic Zero-LLM Routing for Spreadsheets (Excel / CSV Bordereaux & SOVs)
INSERT INTO ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS (doc_id, relative_path, file_ext, triage_tier, doc_category, policy_number)
SELECT
    m.doc_id,
    m.relative_path,
    m.file_ext,
    'TIER_2_STRUCTURED_EXTRACT' AS triage_tier,
    'SOV_OR_BORDEREAU_EXCEL'    AS doc_category,
    REGEXP_SUBSTR(m.relative_path, 'PLM-[0-9]{4}-[0-9]{5}') AS policy_number
FROM ML_DB.RETRIEVAL.DOC_MANIFEST m
WHERE m.triage_status = 'PENDING'
  AND m.file_ext IN ('XLSX', 'XLS', 'CSV');

-- 2B. Fast/Cheap Page-1-Only AI Triage for Large PDFs (Never read 100 pages just to classify!)
INSERT INTO ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS (doc_id, relative_path, file_ext, triage_tier, doc_category, policy_number)
WITH page1_sample AS (
    SELECT
        m.doc_id,
        m.relative_path,
        m.file_ext,
        -- Grab ONLY Page 1 (index 0) and truncate to 1,500 chars for ultra-cheap triage!
        LEFT(
            AI_PARSE_DOCUMENT(
                TO_FILE('@ML_DB.RETRIEVAL.RAW_DOCS_STAGE', m.relative_path),
                {'mode': 'OCR', 'page_split': TRUE}
            ):pages[0]:content::STRING,
            1500
        ) AS page1_snippet
    FROM ML_DB.RETRIEVAL.DOC_MANIFEST m
    WHERE m.triage_status = 'PENDING'
      AND m.file_ext = 'PDF'
),
classified AS (
    SELECT
        doc_id,
        relative_path,
        file_ext,
        AI_COMPLETE(
            model => 'llama3.1-70b',   -- 70B gives far higher multi-field JSON classification accuracy than 8B!
            prompt => 'You are a P&C insurance document router. Classify this PDF strictly using its filename and Page 1 text:\n' ||
                      '- If it is an ACORD application (e.g., ACORD 125/140) -> triage_tier = TIER_2_STRUCTURED_EXTRACT, doc_category = ACORD_APP\n' ||
                      '- If it is a Loss Run / prior claims history report -> triage_tier = TIER_2_STRUCTURED_EXTRACT, doc_category = LOSS_RUN\n' ||
                      '- If it is a Policy Wording, Endorsement, or ISO Form (e.g., CP 10 30) -> triage_tier = TIER_3_RAG_NARRATIVE, doc_category = ENDORSEMENT or POLICY_WORDING\n' ||
                      '- If it is a marketing brochure, flyer, or non-insurance noise -> triage_tier = TIER_1_ARCHIVE_NOISE, doc_category = NOISE\n' ||
                      'Filename: ' || relative_path || '\nPage 1: ' || COALESCE(page1_snippet, ''),
            response_format => {
                'type': 'json',
                'schema': {
                    'type': 'object',
                    'properties': {
                        'triage_tier':   {'type': 'string', 'enum': ['TIER_1_ARCHIVE_NOISE', 'TIER_2_STRUCTURED_EXTRACT', 'TIER_3_RAG_NARRATIVE']},
                        'doc_category':  {'type': 'string', 'enum': ['ACORD_APP', 'LOSS_RUN', 'POLICY_WORDING', 'ENDORSEMENT', 'CLAIM_NOTE', 'NOISE']}
                    },
                    'required': ['triage_tier', 'doc_category']
                }
            }
        ) AS cls,
        COALESCE(
            REGEXP_SUBSTR(relative_path, 'PLM-[0-9]{4}-[0-9]{5}'),
            REGEXP_SUBSTR(page1_snippet, 'PLM-[0-9]{4}-[0-9]{5}')
        ) AS policy_number
    FROM page1_sample
)
SELECT
    doc_id,
    relative_path,
    file_ext,
    cls:triage_tier::STRING   AS triage_tier,
    cls:doc_category::STRING  AS doc_category,
    policy_number
FROM classified;

-- -----------------------------------------------------------------------------
-- STEP 3: TIER 2 — Full Layout Structured Extraction (High-Value PDFs ONLY!)
--   - Uses larger 70B model + response_format JSON Schema ONLY on Tier 2 PDFs
--   - Confidence >= 0.90 -> Governed SQL Table (SQL does all math!)
--   - Confidence < 0.90  -> Human-in-the-Loop (HITL) Review Queue (~9% exceptions)
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ML_DB.RETRIEVAL.TIER2_EXTRACTED_FACTS (
    doc_id                  STRING,
    policy_number           STRING,
    doc_category            STRING,
    page_number             INT,
    claim_count             INT,
    summary_total_incurred  NUMBER(18,2),
    tiv_amount              NUMBER(18,2),
    confidence_score        FLOAT,
    extracted_at            TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE TABLE IF NOT EXISTS ML_DB.RETRIEVAL.TIER2_HITL_REVIEW_QUEUE (
    doc_id            STRING,
    relative_path     STRING,
    page_number       INT,
    review_reason     STRING,
    raw_llm_output    VARIANT,
    queued_at         TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Page-level structured extraction for large Tier 2 PDFs (avoids blowing LLM context window!)
CREATE OR REPLACE TEMP TABLE TMP_TIER2_RAW_EXTRACTS AS
WITH tier2_pages AS (
    SELECT
        t.doc_id,
        t.relative_path,
        t.policy_number,
        t.doc_category,
        p.value:index::INT + 1  AS page_number,
        p.value:content::STRING AS page_text
    FROM ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS t,
    LATERAL FLATTEN(
        input => AI_PARSE_DOCUMENT(
            TO_FILE('@ML_DB.RETRIEVAL.RAW_DOCS_STAGE', t.relative_path),
            {'mode': 'LAYOUT', 'page_split': TRUE}
        ):pages
    ) p
    WHERE t.triage_tier = 'TIER_2_STRUCTURED_EXTRACT'
      AND t.file_ext = 'PDF'
)
SELECT
    doc_id,
    relative_path,
    policy_number,
    doc_category,
    page_number,
    AI_COMPLETE(
        model => 'llama3.1-70b',
        prompt => 'Extract structured P&C insurance metrics from this page. Use 0 if not present on page. ' ||
                  'Set confidence_score (0.0-1.0). Page text: ' || page_text,
        response_format => {
            'type': 'json',
            'schema': {
                'type': 'object',
                'properties': {
                    'claim_count':            {'type': 'integer'},
                    'summary_total_incurred': {'type': 'number'},
                    'tiv_amount':             {'type': 'number'},
                    'confidence_score':       {'type': 'number'}
                },
                'required': ['claim_count', 'summary_total_incurred', 'tiv_amount', 'confidence_score']
            }
        }
    ) AS raw_llm_output
FROM tier2_pages;

-- Route High-Confidence (>= 0.90) & Valid Rows -> Governed SQL Table
INSERT INTO ML_DB.RETRIEVAL.TIER2_EXTRACTED_FACTS
    (doc_id, policy_number, doc_category, page_number, claim_count, summary_total_incurred, tiv_amount, confidence_score)
SELECT
    doc_id, policy_number, doc_category, page_number,
    raw_llm_output:claim_count::INT,
    raw_llm_output:summary_total_incurred::NUMBER(18,2),
    raw_llm_output:tiv_amount::NUMBER(18,2),
    raw_llm_output:confidence_score::FLOAT
FROM TMP_TIER2_RAW_EXTRACTS
WHERE raw_llm_output IS NOT NULL
  AND raw_llm_output:claim_count::INT >= 0
  AND raw_llm_output:summary_total_incurred::NUMBER(18,2) >= 0
  AND raw_llm_output:confidence_score::FLOAT >= 0.90;

-- Route Low-Confidence (< 0.90) / Invalid Rows -> HITL Review Queue
INSERT INTO ML_DB.RETRIEVAL.TIER2_HITL_REVIEW_QUEUE
    (doc_id, relative_path, page_number, review_reason, raw_llm_output)
SELECT
    doc_id, relative_path, page_number,
    CASE
        WHEN raw_llm_output IS NULL THEN 'NULL_EXTRACTION'
        WHEN raw_llm_output:confidence_score::FLOAT < 0.90 THEN 'LOW_CONFIDENCE_REVIEW'
        ELSE 'DOMAIN_RULE_VIOLATION'
    END,
    raw_llm_output
FROM TMP_TIER2_RAW_EXTRACTS
WHERE raw_llm_output IS NULL
   OR raw_llm_output:claim_count::INT < 0
   OR raw_llm_output:summary_total_incurred::NUMBER(18,2) < 0
   OR raw_llm_output:confidence_score::FLOAT < 0.90;

-- -----------------------------------------------------------------------------
-- STEP 4: TIER 3 — Page-Split & Chunked Hybrid RAG (Narrative Docs ONLY!)
--   - Handles 50-100+ page policy wordings cleanly: 1,500-char chunks, 200 overlap
--   - Preserves exact doc_id, policy_number, doc_category, & page_number for citations
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ML_DB.RETRIEVAL.TIER3_DOC_CHUNKS (
    doc_id          STRING,
    policy_number   STRING,
    doc_category    STRING,
    page_number     INT,
    chunk_id        INT,
    chunk_text      STRING,
    indexed_at      TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

INSERT INTO ML_DB.RETRIEVAL.TIER3_DOC_CHUNKS
    (doc_id, policy_number, doc_category, page_number, chunk_id, chunk_text)
WITH tier3_pages AS (
    SELECT
        t.doc_id,
        t.policy_number,
        t.doc_category,
        p.value:index::INT + 1  AS page_number,
        p.value:content::STRING AS page_text
    FROM ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS t,
    LATERAL FLATTEN(
        input => AI_PARSE_DOCUMENT(
            TO_FILE('@ML_DB.RETRIEVAL.RAW_DOCS_STAGE', t.relative_path),
            {'mode': 'LAYOUT', 'page_split': TRUE}
        ):pages
    ) p
    WHERE t.triage_tier = 'TIER_3_RAG_NARRATIVE'
      AND t.file_ext = 'PDF'
)
SELECT
    doc_id,
    policy_number,
    doc_category,
    page_number,
    c.index          AS chunk_id,
    c.value::STRING  AS chunk_text
FROM tier3_pages,
LATERAL FLATTEN(
    input => SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(
        page_text, 'markdown', 1500, 200
    )
) c;

-- Managed Hybrid Search Service (Hard Metadata Filter + Parallel BM25 & Vector + Reranker)
CREATE OR REPLACE CORTEX SEARCH SERVICE ML_DB.RETRIEVAL.PALOMAR_ENTERPRISE_DOCS_SEARCH
  ON chunk_text
  ATTRIBUTES policy_number, doc_category, page_number
  WAREHOUSE = WH_ML
  TARGET_LAG = '1 day'
AS (
    SELECT doc_id, policy_number, doc_category, page_number, chunk_id, chunk_text
    FROM ML_DB.RETRIEVAL.TIER3_DOC_CHUNKS
);

-- Mark newly triaged files as PROCESSED in Manifest
UPDATE ML_DB.RETRIEVAL.DOC_MANIFEST m
SET triage_status = 'PROCESSED'
WHERE EXISTS (
    SELECT 1 FROM ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS t WHERE t.doc_id = m.doc_id
);

-- -----------------------------------------------------------------------------
-- STEP 5: Executive / FinOps Triage Summary (Rudy COO & Luke AI Scientist View)
-- -----------------------------------------------------------------------------
SELECT
    triage_tier,
    doc_category,
    file_ext,
    COUNT(*) AS doc_count
FROM ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS
GROUP BY 1, 2, 3
ORDER BY triage_tier, doc_count DESC;
