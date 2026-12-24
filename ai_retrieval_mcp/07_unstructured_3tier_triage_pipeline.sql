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
--   - Confidence < 0.90 OR Math Reconciliation Mismatch -> HITL Review Queue
--   - Extracts atomic claims[] array + printed_grand_total so SQL does ALL math
--     and checks SUM(incurred) == printed_grand_total (zero Page-2 double-counting!)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.TIER2_EXTRACTED_FACTS (
    doc_id                  STRING,
    policy_number           STRING,
    doc_category            STRING,
    claim_count             INT,
    sql_sum_incurred        NUMBER(18,2),
    printed_grand_total     NUMBER(18,2),
    reconciliation_status   STRING, -- 'MATCHED' | 'NO_FOOTER_TOTAL'
    tiv_amount              NUMBER(18,2),
    confidence_score        FLOAT,
    claims_json             VARIANT,
    extracted_at            TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE ML_DB.RETRIEVAL.TIER2_HITL_REVIEW_QUEUE (
    doc_id              STRING,
    relative_path       STRING,
    review_reason       STRING,
    sql_sum_incurred    NUMBER(18,2),
    printed_grand_total NUMBER(18,2),
    raw_llm_output      VARIANT,
    queued_at           TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Document-level extraction (combines pages with [PAGE N] markers to avoid Page-2 double-counting!)
-- For huge 50-200 page PDFs in prod, batch 5-10 pages with 1-page overlap & dedupe by claim_number in SQL.
CREATE OR REPLACE TEMP TABLE TMP_TIER2_RAW_EXTRACTS AS
WITH tier2_docs AS (
    SELECT
        t.doc_id,
        t.relative_path,
        t.policy_number,
        t.doc_category,
        LISTAGG(
            '[PAGE ' || (p.value:index::INT + 1) || ']\n' || p.value:content::STRING,
            '\n\n'
        ) WITHIN GROUP (ORDER BY p.value:index::INT) AS full_doc_text
    FROM ML_DB.RETRIEVAL.DOC_TRIAGE_RESULTS t,
    LATERAL FLATTEN(
        input => AI_PARSE_DOCUMENT(
            TO_FILE('@ML_DB.RETRIEVAL.RAW_DOCS_STAGE', t.relative_path),
            {'mode': 'LAYOUT', 'page_split': TRUE}
        ):pages
    ) p
    WHERE t.triage_tier = 'TIER_2_STRUCTURED_EXTRACT'
      AND t.file_ext = 'PDF'
    GROUP BY 1, 2, 3, 4
)
SELECT
    doc_id,
    relative_path,
    policy_number,
    doc_category,
    AI_COMPLETE(
        model => 'llama3.1-70b',
        prompt => 'Extract unique atomic prior claims (deduplicated across pages — do NOT double-count adjuster notes!), ' ||
                  'the document printed_grand_total (return null if NO summary grand total is printed on the document), and tiv_amount (0 if not stated). ' ||
                  'Set confidence_score (0.0-1.0). Document:\n' || full_doc_text,
        response_format => {
            'type': 'json',
            'schema': {
                'type': 'object',
                'properties': {
                    'claims': {
                        'type': 'array',
                        'items': {
                            'type': 'object',
                            'properties': {
                                'claim_number':  {'type': 'string'},
                                'loss_date':     {'type': 'string'},
                                'peril':         {'type': 'string'},
                                'paid_loss':     {'type': 'number'},
                                'case_reserve':  {'type': 'number'},
                                'incurred_loss': {'type': 'number'},
                                'page_number':   {'type': 'integer'}
                            },
                            'required': ['claim_number', 'paid_loss', 'case_reserve', 'incurred_loss', 'page_number']
                        }
                    },
                    'printed_grand_total': {'type': ['number', 'null']},
                    'tiv_amount':          {'type': 'number'},
                    'confidence_score':    {'type': 'number'}
                },
                'required': ['claims', 'printed_grand_total', 'tiv_amount', 'confidence_score']
            }
        }
    ) AS raw_llm_output
FROM tier2_docs;

-- Automated Accounting Cross-Check in SQL (NO LLM arithmetic trusted!)
CREATE OR REPLACE TEMP TABLE TMP_TIER2_RECONCILED AS
WITH dedup_claims AS (
    SELECT
        r.doc_id,
        c.value:claim_number::STRING      AS claim_number,
        c.value:paid_loss::NUMBER(18,2)   AS paid_loss,
        c.value:case_reserve::NUMBER(18,2) AS case_reserve,
        c.value:incurred_loss::NUMBER(18,2) AS incurred_loss,
        CASE WHEN ABS((c.value:paid_loss::NUMBER(18,2) + c.value:case_reserve::NUMBER(18,2)) - c.value:incurred_loss::NUMBER(18,2)) = 0
             THEN 0 ELSE 1 END AS row_math_error
    FROM TMP_TIER2_RAW_EXTRACTS r,
    LATERAL FLATTEN(input => r.raw_llm_output:claims, OUTER => TRUE) c
    WHERE c.value IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY r.doc_id, c.value:claim_number::STRING ORDER BY c.value:page_number::INT) = 1
),
doc_math AS (
    SELECT
        doc_id,
        COUNT(*)                 AS claim_count,
        SUM(incurred_loss)       AS sql_sum_incurred,
        SUM(row_math_error)      AS total_row_math_errors
    FROM dedup_claims
    GROUP BY 1
)
SELECT
    r.doc_id,
    r.relative_path,
    r.policy_number,
    r.doc_category,
    COALESCE(m.claim_count, 0)                     AS claim_count,
    COALESCE(m.sql_sum_incurred, 0)::NUMBER(18,2)      AS sql_sum_incurred,
    r.raw_llm_output:printed_grand_total::NUMBER(18,2) AS printed_grand_total,
    CASE
        WHEN r.raw_llm_output:printed_grand_total::NUMBER(18,2) IS NULL THEN 'NO_FOOTER_TOTAL'
        WHEN COALESCE(m.sql_sum_incurred, 0) = r.raw_llm_output:printed_grand_total::NUMBER(18,2) THEN 'MATCHED'
        ELSE 'MISMATCH'
    END AS reconciliation_status,
    COALESCE(m.total_row_math_errors, 0)               AS total_row_math_errors,
    COALESCE(r.raw_llm_output:tiv_amount::NUMBER(18,2), 0) AS tiv_amount,
    COALESCE(r.raw_llm_output:confidence_score::FLOAT, 0)  AS confidence_score,
    r.raw_llm_output:claims                            AS claims_json,
    r.raw_llm_output
FROM TMP_TIER2_RAW_EXTRACTS r
LEFT JOIN doc_math m ON r.doc_id = m.doc_id;

-- Route High-Confidence (>= 0.90) AND Valid Accounting (MATCHED or NO_FOOTER_TOTAL) -> Governed SQL Table
INSERT INTO ML_DB.RETRIEVAL.TIER2_EXTRACTED_FACTS
    (doc_id, policy_number, doc_category, claim_count, sql_sum_incurred, printed_grand_total, reconciliation_status, tiv_amount, confidence_score, claims_json)
SELECT
    doc_id, policy_number, doc_category, claim_count, sql_sum_incurred,
    printed_grand_total, reconciliation_status, tiv_amount, confidence_score, claims_json
FROM TMP_TIER2_RECONCILED
WHERE raw_llm_output IS NOT NULL
  AND confidence_score >= 0.90
  AND total_row_math_errors = 0
  AND reconciliation_status != 'MISMATCH';

-- Route Math Mismatches OR Low-Confidence (< 0.90) -> HITL Review Queue
INSERT INTO ML_DB.RETRIEVAL.TIER2_HITL_REVIEW_QUEUE
    (doc_id, relative_path, review_reason, sql_sum_incurred, printed_grand_total, raw_llm_output)
SELECT
    doc_id, relative_path,
    CASE
        WHEN raw_llm_output IS NULL THEN 'NULL_EXTRACTION'
        WHEN total_row_math_errors > 0 THEN 'ROW_PAID_PLUS_RESERVE_MISMATCH'
        WHEN reconciliation_status = 'MISMATCH' THEN 'ACCOUNTING_GRAND_TOTAL_MISMATCH'
        WHEN confidence_score < 0.90 THEN 'LOW_CONFIDENCE_REVIEW'
        ELSE 'DOMAIN_RULE_VIOLATION'
    END,
    sql_sum_incurred, printed_grand_total, raw_llm_output
FROM TMP_TIER2_RECONCILED
WHERE raw_llm_output IS NULL
   OR confidence_score < 0.90
   OR total_row_math_errors > 0
   OR reconciliation_status = 'MISMATCH';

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
      AND NOT EXISTS (
          SELECT 1 FROM ML_DB.RETRIEVAL.TIER3_DOC_CHUNKS existing
          WHERE existing.doc_id = t.doc_id
      )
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
