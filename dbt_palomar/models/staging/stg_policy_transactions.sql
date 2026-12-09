SELECT
    pa.txn_id,
    xw_pol.golden_id AS golden_policy_id,
    xw_ins.golden_id AS golden_insured_id,
    xw_brk.golden_id AS golden_broker_id,
    xw_loc.golden_id AS golden_location_id,
    pa.source_system,
    pa.policy_number AS source_policy_id,
    pa.source_insured_id,
    pa.line_of_business,
    pa.peril_code,
    pa.txn_type,
    pa.effective_date,
    pa.expiration_date,
    pa.recorded_ts,
    pa.written_premium_delta,
    pa.earned_premium_delta,
    pa.tiv_amount,
    pa.limit_amount,
    pa.deductible_amount,
    pa.aal_cat_model,
    pa.policy_status
FROM {{ source('raw_insurance', 'RAW_POLICY_ADMIN') }} pa
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_pol
  ON xw_pol.entity_type = 'POLICY' AND xw_pol.source_system = pa.source_system
 AND xw_pol.source_id = pa.policy_number AND xw_pol.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_ins
  ON xw_ins.entity_type = 'INSURED' AND xw_ins.source_system = pa.source_system
 AND xw_ins.source_id = pa.source_insured_id AND xw_ins.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_brk
  ON xw_brk.entity_type = 'BROKER' AND xw_brk.source_system = pa.source_system
 AND xw_brk.source_id = pa.source_broker_id AND xw_brk.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_loc
  ON xw_loc.entity_type = 'LOCATION' AND xw_loc.source_system = pa.source_system
 AND xw_loc.source_id = pa.source_location_id AND xw_loc.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
