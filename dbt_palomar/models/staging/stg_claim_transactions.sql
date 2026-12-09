SELECT
    tc.claim_txn_id,
    xw_clm.golden_id AS golden_claim_id,
    xw_pol.golden_id AS golden_policy_id,
    xw_ins.golden_id AS golden_insured_id,
    tc.source_system,
    tc.source_claim_id,
    tc.source_insured_id,
    tc.peril_code,
    tc.accident_date,
    tc.recorded_ts,
    tc.paid_loss_delta,
    tc.reserve_delta,
    tc.incurred_loss_delta,
    tc.claim_status
FROM {{ source('raw_insurance', 'RAW_TPA_CLAIMS') }} tc
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_clm
  ON xw_clm.entity_type = 'CLAIM' AND xw_clm.source_system = tc.source_system
 AND xw_clm.source_id = tc.source_claim_id AND xw_clm.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_pol
  ON xw_pol.entity_type = 'POLICY' AND xw_pol.source_system = tc.source_system
 AND xw_pol.source_id = tc.policy_number_raw AND xw_pol.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw_ins
  ON xw_ins.entity_type = 'INSURED' AND xw_ins.source_system = tc.source_system
 AND xw_ins.source_id = tc.source_insured_id AND xw_ins.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
