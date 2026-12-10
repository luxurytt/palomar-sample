# =============================================================================
# STEP 4: Snowflake Feature Store + Geospatial Cat Features + Model Registry
# Run inside a Snowflake Notebook (or Snowpark Python session)
# =============================================================================

from snowflake.snowpark.context import get_active_session
from snowflake.ml.feature_store import FeatureStore, Entity, FeatureView, CreationMode
from snowflake.ml.registry import Registry
import xgboost as xgb

session = get_active_session()
session.use_role("ROLE_AI_ENGINEER")
session.use_warehouse("WH_ML")

# 1. Initialize Feature Store
fs = FeatureStore(
    session=session,
    database="ML_DB",
    name="FEATURES",
    default_warehouse="WH_ML",
    creation_mode=CreationMode.CREATE_IF_NOT_EXIST,
)

# 2. Register Canonical Entities
broker_entity = Entity(name="BROKER", join_keys=["GOLDEN_BROKER_ID"], desc="Golden Broker")
loc_entity = Entity(name="LOCATION", join_keys=["GOLDEN_LOCATION_ID"], desc="Golden Location")
fs.register_entity(broker_entity)
fs.register_entity(loc_entity)

# 3. FeatureView 1: Broker Risk Features (Underwriting & Claims)
broker_df = session.sql("""
    SELECT
        golden_broker_id,
        valuation_date AS feature_ts,
        ROUND(SUM(incurred_loss) / NULLIF(SUM(earned_premium), 0), 4) AS broker_loss_ratio,
        COUNT(DISTINCT golden_policy_id) AS broker_active_policies,
        SUM(written_premium) AS broker_written_premium
    FROM PROD_DB.CONFORMED.FCT_POLICY_VALUATION
    GROUP BY 1, 2
""")

broker_fv = fs.register_feature_view(
    FeatureView(
        name="BROKER_RISK_FEATURES",
        entities=[broker_entity],
        feature_df=broker_df,
        timestamp_col="FEATURE_TS",
        refresh_freq="1 day",
        desc="Point-in-time broker loss ratio and policy volume",
    ),
    version="v1",
    block=True,
    overwrite=True,
)

# 4. FeatureView 2: Geospatial Catastrophe Exposure Features (ST_DISTANCE)
cat_df = session.sql("""
    SELECT
        e.golden_location_id,
        e.valuation_date AS feature_ts,
        MAX(e.tiv_amount) AS location_tiv,
        SUM(e.aal_cat_model) AS location_total_aal,
        -- Distance in km to San Andreas / Coastline reference point (Geospatial!)
        MAX(ROUND(ST_DISTANCE(l.geo_point, ST_MAKEPOINT(-118.495110, 34.011890)) / 1000, 2)) AS dist_to_coast_ref_km
    FROM PROD_DB.CONFORMED.FCT_EXPOSURE_VALUATION e
    JOIN PROD_DB.CONFORMED.DIM_LOCATION l
      ON e.golden_location_id = l.golden_location_id
    GROUP BY 1, 2
""")

cat_fv = fs.register_feature_view(
    FeatureView(
        name="LOCATION_CAT_EXPOSURE",
        entities=[loc_entity],
        feature_df=cat_df,
        timestamp_col="FEATURE_TS",
        refresh_freq="1 day",
        desc="Geospatial catastrophe TIV, AAL, and coastal distance features",
    ),
    version="v1",
    block=True,
    overwrite=True,
)

# 5. Create Training Spine & Generate Leak-Free ASOF JOIN Dataset
session.sql("""
    CREATE OR REPLACE TABLE ML_DB.TRAINING_SPINES.HISTORICAL_SUBMISSIONS AS
    SELECT
        txn_id AS submission_id,
        golden_broker_id,
        golden_location_id,
        recorded_ts AS submission_ts,
        CASE WHEN written_premium_delta > 30000 THEN 1 ELSE 0 END AS target_high_premium
    FROM PROD_DB.STAGING.STG_POLICY_TRANSACTIONS
""").collect()

spine_df = session.table("ML_DB.TRAINING_SPINES.HISTORICAL_SUBMISSIONS")
training_ds = fs.generate_dataset(
    name="SUBMISSION_RISK_TRAIN_DS",
    version="v1",
    spine_df=spine_df,
    features=[broker_fv, cat_fv],
    spine_timestamp_col="SUBMISSION_TS",
)

# 6. Train XGBoost & Log to Snowflake Model Registry with Full Lineage
pdf = training_ds.read.to_pandas().fillna(0)
feature_cols = ["BROKER_LOSS_RATIO", "BROKER_ACTIVE_POLICIES", "LOCATION_TIV", "LOCATION_TOTAL_AAL", "DIST_TO_COAST_REF_KM"]
model = xgb.XGBClassifier(n_estimators=20, max_depth=3, random_state=42)
model.fit(pdf[feature_cols], pdf["TARGET_HIGH_PREMIUM"])

session.use_database("ML_DB")
session.use_schema("MODELS")

reg = Registry(session=session, database_name="ML_DB", schema_name="MODELS")
mv = reg.log_model(
    model=model,
    model_name="SUBMISSION_RISK_XGB",
    version_name="v1",
    sample_input_data=training_ds.read.to_snowpark_dataframe().select(feature_cols).fillna(0),
    metrics={"train_rows": len(pdf)},
    comment="Trained on BROKER_RISK_FEATURES:v1 and LOCATION_CAT_EXPOSURE:v1",
)
mv.set_alias("PROD")
print("Logged SUBMISSION_RISK_XGB:v1 (PROD) with full Feature Store -> Dataset -> Model lineage!")
