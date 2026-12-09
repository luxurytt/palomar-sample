SELECT DISTINCT
    xw.golden_id AS golden_broker_id,
    pa.broker_name,
    pa.broker_npn AS npn,
    pa.state_code AS office_state
FROM {{ source('raw_insurance', 'RAW_POLICY_ADMIN') }} pa
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw
  ON xw.entity_type = 'BROKER' AND xw.source_system = pa.source_system
 AND xw.source_id = pa.source_broker_id AND xw.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
QUALIFY ROW_NUMBER() OVER (PARTITION BY xw.golden_id ORDER BY pa.recorded_ts DESC) = 1
