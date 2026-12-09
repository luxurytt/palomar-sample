SELECT DISTINCT
    xw.golden_id AS golden_location_id,
    'BLD-' || SUBSTR(MD5(UPPER(TRIM(pa.street_address)) || '|' || pa.zip5), 1, 8) AS golden_building_id,
    pa.street_address AS std_street,
    pa.unit AS std_unit,
    pa.city,
    pa.state_code,
    pa.zip5,
    pa.latitude,
    pa.longitude,
    ST_MAKEPOINT(pa.longitude, pa.latitude) AS geo_point
FROM {{ source('raw_insurance', 'RAW_POLICY_ADMIN') }} pa
JOIN {{ source('mdm', 'ENTITY_CROSSWALK') }} xw
  ON xw.entity_type = 'LOCATION' AND xw.source_system = pa.source_system
 AND xw.source_id = pa.source_location_id AND xw.valid_to = '9999-12-31 23:59:59'::TIMESTAMP_NTZ
QUALIFY ROW_NUMBER() OVER (PARTITION BY xw.golden_id ORDER BY pa.recorded_ts DESC) = 1
