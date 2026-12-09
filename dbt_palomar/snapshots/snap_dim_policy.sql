{% snapshot snap_dim_policy %}
{{
    config(
      target_schema='SNAPSHOTS',
      unique_key='golden_policy_id',
      strategy='timestamp',
      updated_at='recorded_ts'
    )
}}

SELECT
    golden_policy_id,
    source_policy_id AS policy_number,
    golden_insured_id,
    golden_broker_id,
    line_of_business,
    effective_date,
    expiration_date,
    policy_status,
    recorded_ts
FROM {{ ref('stg_policy_transactions') }}
QUALIFY ROW_NUMBER() OVER (PARTITION BY golden_policy_id ORDER BY recorded_ts DESC) = 1

{% endsnapshot %}
