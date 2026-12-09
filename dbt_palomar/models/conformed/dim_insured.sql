SELECT DISTINCT
    xw.golden_id AS golden_insured_id,
    pa.insured_name,
    pa.fein,
    pa.state_code AS primary_state
FROM {{ source('raw_insurance', 'RAW_POLICY_ADMIN') }} pa
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw
  ON xw.entity_type = 'INSURED' AND xw.source_system = pa.source_system
 AND xw.source_id = pa.source_insured_id AND xw.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
QUALIFY ROW_NUMBER() OVER (PARTITION BY xw.golden_id ORDER BY pa.recorded_ts DESC) = 1
