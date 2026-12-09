-- =============================================================================
-- STEP 1: Trap-Rich P&C Sample Data (~20 rows per source table)
-- Covers: Future-dated & backdated policies, late-reported claims (IBNR),
-- fact-to-fact fan-out, shared-address false-merge trap, hard FEIN veto,
-- gray-zone LLM entity matches, bad bordereaux quarantine, & unstructured docs.
-- =============================================================================

USE ROLE SVC_DBT_PROD;
USE WAREHOUSE WH_DBT_ETL;
USE DATABASE RAW_DB;
USE SCHEMA INSURANCE;

-- -----------------------------------------------------------------------------
-- 1. RAW_POLICY_ADMIN (20 rows)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RAW_DB.INSURANCE.RAW_POLICY_ADMIN (
    txn_id                STRING,
    source_system         STRING,
    policy_number         STRING,
    source_insured_id     STRING,
    insured_name          STRING,
    fein                  STRING,
    source_broker_id      STRING,
    broker_name           STRING,
    broker_npn            STRING,
    source_location_id    STRING,
    street_address        STRING,
    unit                  STRING,
    city                  STRING,
    state_code            STRING,
    zip5                  STRING,
    latitude              NUMBER(9,6),
    longitude             NUMBER(9,6),
    line_of_business      STRING,
    peril_code            STRING,
    txn_type              STRING,
    effective_date        DATE,
    expiration_date       DATE,
    recorded_ts           TIMESTAMP_NTZ,
    written_premium_delta NUMBER(18,2),
    earned_premium_delta  NUMBER(18,2),
    tiv_amount            NUMBER(18,2),
    limit_amount          NUMBER(18,2),
    deductible_amount     NUMBER(18,2),
    aal_cat_model         NUMBER(18,2),
    policy_status         STRING
);

INSERT INTO RAW_DB.INSURANCE.RAW_POLICY_ADMIN VALUES
-- POL-100: Coastal Bakery LLC (Future-dated 01/06 + Endorsement 03/15 -> tests fan-out & bitemporal)
('TXN-001','POLICY_ADMIN','PLM-2026-00100','P-10','Coastal Bakery LLC','95-1112222','B-01','Pacific Specialty Brokers','881234','L-101','100 Harbor Blvd','Ste 101','San Diego','CA','92101',32.715736,-117.161087,'COMMERCIAL_PROP','WATER','NEW_BUSINESS','2026-01-06','2027-01-06','2026-01-05 09:00:00',12000,1000,1500000,250000,5000,850,'IN_FORCE'),
('TXN-002','POLICY_ADMIN','PLM-2026-00100','P-10','Coastal Bakery LLC','95-1112222','B-01','Pacific Specialty Brokers','881234','L-101','100 Harbor Blvd','Ste 101','San Diego','CA','92101',32.715736,-117.161087,'COMMERCIAL_PROP','EQ','ENDORSEMENT','2026-03-15','2027-01-06','2026-03-12 14:30:00',2400,200,1500000,1000000,50000,4200,'IN_FORCE'),

-- POL-102: Coastal Marine LLC (SAME BUILDING 100 Harbor Blvd, Ste 202 -> Shared-Address Trap!)
('TXN-003','POLICY_ADMIN','PLM-2026-00102','P-22','Coastal Marine LLC','95-8889999','B-01','Pacific Specialty Brokers','881234','L-202','100 Harbor Blvd','Ste 202','San Diego','CA','92101',32.715736,-117.161087,'INLAND_MARINE','WATER','NEW_BUSINESS','2026-01-08','2027-01-08','2026-01-08 10:00:00',18000,1500,2200000,500000,10000,1200,'IN_FORCE'),

-- POL-103: Pacific Sun Hotels (Backdated + Cancelled mid-term -> tests SCD2 dim_policy)
('TXN-004','POLICY_ADMIN','PLM-2026-00103','P-30','Pacific Sun Hotels Inc','95-3334444','B-02','Golden Gate Risk Advisors','774411','L-301','450 Ocean Ave',NULL,'Santa Monica','CA','90401',34.011890,-118.495110,'EARTHQUAKE','EQ','NEW_BUSINESS','2026-01-01','2027-01-01','2026-01-12 11:00:00',45000,3750,8000000,5000000,250000,18500,'IN_FORCE'),
('TXN-005','POLICY_ADMIN','PLM-2026-00103','P-30','Pacific Sun Hotels Inc','95-3334444','B-02','Golden Gate Risk Advisors','774411','L-301','450 Ocean Ave',NULL,'Santa Monica','CA','90401',34.011890,-118.495110,'EARTHQUAKE','EQ','CANCELLATION','2026-04-10','2026-04-10','2026-04-10 16:00:00',-30000,-2500,8000000,5000000,250000,18500,'CANCELLED'),

-- POL-104 to POL-115: Diverse Specialty Policies (EQ, Wind, Builders Risk, Flood)
('TXN-006','POLICY_ADMIN','PLM-2026-00104','P-40','Bayview Vineyards LLC','94-5551111','B-02','Golden Gate Risk Advisors','774411','L-401','900 Napa Valley Rd',NULL,'Napa','CA','94558',38.297538,-122.286865,'EARTHQUAKE','EQ','NEW_BUSINESS','2026-01-15','2027-01-15','2026-01-14 08:30:00',32000,2667,6000000,4000000,100000,12400,'IN_FORCE'),
('TXN-007','POLICY_ADMIN','PLM-2026-00105','P-50','Miami Palms Condo Assoc','59-2223333','B-03','Atlantic Coastal Brokers','993322','L-501','2200 Collins Ave',NULL,'Miami Beach','FL','33139',25.798230,-80.128670,'COMMERCIAL_PROP','WIND','NEW_BUSINESS','2026-02-01','2027-02-01','2026-01-25 13:15:00',64000,5333,12000000,8000000,500000,29000,'IN_FORCE'),
('TXN-008','POLICY_ADMIN','PLM-2026-00106','P-60','Sierra Timber Builders','91-4445555','B-01','Pacific Specialty Brokers','881234','L-601','120 Pine Ridge Way',NULL,'Truckee','CA','96161',39.327962,-120.183253,'BUILDERS_RISK','FIRE','NEW_BUSINESS','2026-02-05','2027-02-05','2026-02-04 15:00:00',28000,2333,4500000,3000000,50000,9800,'IN_FORCE'),
('TXN-009','POLICY_ADMIN','PLM-2026-00107','P-70','Gulf Coast Logistics Corp','76-7778888','B-03','Atlantic Coastal Brokers','993322','L-701','500 Ship Channel Dr',NULL,'Houston','TX','77012',29.719949,-95.284965,'COMMERCIAL_PROP','WIND','NEW_BUSINESS','2026-02-10','2027-02-10','2026-02-09 11:20:00',51000,4250,9500000,6000000,250000,21000,'IN_FORCE'),
('TXN-010','POLICY_ADMIN','PLM-2026-00108','P-80','Redwood Tech Campus LP','94-6667777','B-02','Golden Gate Risk Advisors','774411','L-801','1500 Sand Hill Rd','Bldg A','Menlo Park','CA','94025',37.424106,-122.212328,'EARTHQUAKE','EQ','NEW_BUSINESS','2026-02-15','2027-02-15','2026-02-12 09:45:00',75000,6250,15000000,10000000,500000,34000,'IN_FORCE'),
('TXN-011','POLICY_ADMIN','PLM-2026-00109','P-90','Smith Roofing LLC','74-1110001','B-04','Lone Star Specialty','556677','L-901','300 Congress Ave','Ste 400','Austin','TX','78701',30.265460,-97.743720,'BUILDERS_RISK','WIND','NEW_BUSINESS','2026-02-20','2027-02-20','2026-02-18 10:10:00',19000,1583,2500000,2000000,25000,4100,'IN_FORCE'),
('TXN-012','POLICY_ADMIN','PLM-2026-00110','P-91','Smith Roofing Inc','74-9990009','B-04','Lone Star Specialty','556677','L-902','300 Congress Ave','Ste 400','Austin','TX','78701',30.265460,-97.743720,'BUILDERS_RISK','WIND','NEW_BUSINESS','2026-02-22','2027-02-22','2026-02-21 16:00:00',21000,1750,2800000,2000000,25000,4500,'IN_FORCE'), -- Hard FEIN Veto test!
('TXN-013','POLICY_ADMIN','PLM-2026-00111','P-100','Catalina Island Ferry Co','95-1239876','B-01','Pacific Specialty Brokers','881234','L-1001','10 Berth Way',NULL,'Long Beach','CA','90802',33.760740,-118.194530,'INLAND_MARINE','WATER','NEW_BUSINESS','2026-03-01','2027-03-01','2026-02-26 12:00:00',38000,3167,5500000,4000000,100000,8200,'IN_FORCE'),
('TXN-014','POLICY_ADMIN','PLM-2026-00112','P-110','SoCal Medical Plaza','95-4561234','B-01','Pacific Specialty Brokers','881234','L-1101','800 Wilshire Blvd',NULL,'Los Angeles','CA','90017',34.051020,-118.258490,'EARTHQUAKE','EQ','NEW_BUSINESS','2026-03-05','2027-03-05','2026-03-03 14:00:00',54000,4500,11000000,7500000,250000,22500,'IN_FORCE'),
('TXN-015','POLICY_ADMIN','PLM-2026-00113','P-120','Tampa Bay Marina LLC','59-8884444','B-03','Atlantic Coastal Brokers','993322','L-1201','400 Bayshore Blvd',NULL,'Tampa','FL','33606',27.934790,-82.460120,'COMMERCIAL_PROP','WIND','NEW_BUSINESS','2026-03-10','2027-03-10','2026-03-08 09:30:00',42000,3500,7000000,5000000,150000,19000,'IN_FORCE'),
('TXN-016','POLICY_ADMIN','PLM-2026-00105','P-50','Miami Palms Condo Assoc','59-2223333','B-03','Atlantic Coastal Brokers','993322','L-501','2200 Collins Ave',NULL,'Miami Beach','FL','33139',25.798230,-80.128670,'COMMERCIAL_PROP','WIND','ENDORSEMENT','2026-03-20','2027-02-01','2026-03-18 11:00:00',8000,667,13000000,9000000,500000,31000,'IN_FORCE'),
('TXN-017','POLICY_ADMIN','PLM-2026-00108','P-80','Redwood Tech Campus LP','94-6667777','B-02','Golden Gate Risk Advisors','774411','L-801','1500 Sand Hill Rd','Bldg A','Menlo Park','CA','94025',37.424106,-122.212328,'EARTHQUAKE','EQ','ENDORSEMENT','2026-03-25','2027-02-15','2026-03-22 15:45:00',10000,833,17000000,12000000,500000,38000,'IN_FORCE'),
('TXN-018','POLICY_ADMIN','PLM-2026-00114','P-130','Delta Rice Silos Co','71-3332222','B-04','Lone Star Specialty','556677','L-1301','1200 River Rd',NULL,'Little Rock','AR','72202',34.746481,-92.289595,'COMMERCIAL_PROP','WIND','NEW_BUSINESS','2026-03-28','2027-03-28','2026-03-26 10:00:00',26000,2167,4000000,3000000,50000,6700,'IN_FORCE'),
('TXN-019','POLICY_ADMIN','PLM-2026-00115','P-140','Key West Resorts Ltd','59-7771111','B-03','Atlantic Coastal Brokers','993322','L-1401','1 Whitehead St',NULL,'Key West','FL','33040',24.555059,-81.805827,'COMMERCIAL_PROP','WIND','NEW_BUSINESS','2026-04-01','2027-04-01','2026-03-30 14:20:00',82000,6833,18000000,12000000,500000,44000,'IN_FORCE'),
('TXN-020','POLICY_ADMIN','PLM-2026-00116','P-150','Big Sur Cliff Lodge','94-9998888','B-02','Golden Gate Risk Advisors','774411','L-1501','48000 Hwy 1',NULL,'Big Sur','CA','93920',36.270421,-121.807976,'COMMERCIAL_PROP','FIRE','NEW_BUSINESS','2026-04-05','2027-04-05','2026-04-02 17:00:00',47000,3917,8500000,6000000,150000,19500,'IN_FORCE');

-- -----------------------------------------------------------------------------
-- 2. RAW_TPA_CLAIMS (20 rows) - Late reporting, fan-out, missing FEINs, typos
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RAW_DB.INSURANCE.RAW_TPA_CLAIMS (
    claim_txn_id        STRING,
    source_system       STRING,
    source_claim_id     STRING,
    policy_number_raw   STRING,
    source_insured_id   STRING,
    insured_name_raw    STRING,
    fein_raw            STRING,
    peril_code          STRING,
    accident_date       DATE,
    recorded_ts         TIMESTAMP_NTZ,
    paid_loss_delta     NUMBER(18,2),
    reserve_delta       NUMBER(18,2),
    incurred_loss_delta NUMBER(18,2),
    claim_status        STRING
);

INSERT INTO RAW_DB.INSURANCE.RAW_TPA_CLAIMS VALUES
-- Late-reported Jan storm on POL-100 (Missing FEIN -> HITL/LLM match to A-99)
('CLM-TXN-01','TPA_FEED','TPA-CLM-999','PLM 2026 00100','A-99','Coastal Bakery','NULL','WATER','2026-01-15','2026-02-20 10:00:00',1000,2000,3000,'OPEN'),
('CLM-TXN-02','TPA_FEED','TPA-CLM-999','PLM-2026-00100','A-99','Coastal Bakery LLC',NULL,'WATER','2026-01-15','2026-03-18 11:00:00',1500,-500,1000,'OPEN'), -- Reserve adjustment!
('CLM-TXN-03','TPA_FEED','TPA-CLM-1000','PLM-2026-00100','A-99','Coastal Bakery LLC',NULL,'EQ','2026-03-16','2026-03-28 09:00:00',500,1500,2000,'OPEN'), -- 2nd claim on POL-100 (fan-out test!)

-- Claims on POL-102 (Coastal Marine - Ste 202)
('CLM-TXN-04','TPA_FEED','TPA-CLM-1001','PLM-2026-00102','A-202','Coastal Marine LLC','95-8889999','WATER','2026-02-02','2026-02-25 14:00:00',4000,1000,5000,'OPEN'),
('CLM-TXN-05','TPA_FEED','TPA-CLM-1001','PLM-2026-00102','A-202','Coastal Marine LLC','95-8889999','WATER','2026-02-02','2026-03-29 16:00:00',1000,-1000,0,'CLOSED'),

-- Claims on POL-103 (Pacific Sun Hotels - late report after cancellation!)
('CLM-TXN-06','TPA_FEED','TPA-CLM-1002','PLM-2026-00103','A-30','Pacific Sun Hospitality',NULL,'EQ','2026-01-20','2026-03-05 12:00:00',12000,18000,30000,'OPEN'),
('CLM-TXN-07','TPA_FEED','TPA-CLM-1002','PLM-2026-00103','A-30','Pacific Sun Hospitality',NULL,'EQ','2026-01-20','2026-04-15 15:00:00',8000,2000,10000,'OPEN'),

-- Claims across remaining policies
('CLM-TXN-08','TPA_FEED','TPA-CLM-1003','PLM-2026-00104','A-40','Bayview Vineyards','94-5551111','EQ','2026-02-14','2026-02-26 10:00:00',2500,7500,10000,'OPEN'),
('CLM-TXN-09','TPA_FEED','TPA-CLM-1004','PLM-2026-00105','A-50','Miami Palms Condo',NULL,'WIND','2026-02-22','2026-03-10 08:30:00',15000,25000,40000,'OPEN'),
('CLM-TXN-10','TPA_FEED','TPA-CLM-1005','PLM-2026-00105','A-50','Miami Palms Condo Assoc','59-2223333','WIND','2026-03-21','2026-03-30 13:00:00',5000,10000,15000,'OPEN'),
('CLM-TXN-11','TPA_FEED','TPA-CLM-1006','PLM-2026-00106','A-60','Sierra Timber Builders','91-4445555','FIRE','2026-02-18','2026-03-01 11:00:00',6000,4000,10000,'OPEN'),
('CLM-TXN-12','TPA_FEED','TPA-CLM-1007','PLM-2026-00107','A-70','Gulf Coast Logistics',NULL,'WIND','2026-02-25','2026-03-22 14:15:00',9000,11000,20000,'OPEN'),
('CLM-TXN-13','TPA_FEED','TPA-CLM-1008','PLM-2026-00108','A-80','Redwood Tech Campus','94-6667777','EQ','2026-03-02','2026-03-15 16:40:00',3000,7000,10000,'OPEN'),
('CLM-TXN-14','TPA_FEED','TPA-CLM-1009','PLM-2026-00109','A-90','Smith Roofing LLC','74-1110001','WIND','2026-03-04','2026-03-20 09:00:00',2000,3000,5000,'OPEN'),
('CLM-TXN-15','TPA_FEED','TPA-CLM-1010','PLM-2026-00110','A-91','Smith Roofing Inc','74-9990009','WIND','2026-03-06','2026-03-25 10:30:00',4500,1500,6000,'OPEN'),
('CLM-TXN-16','TPA_FEED','TPA-CLM-1011','PLM-2026-00111','A-100','Catalina Island Ferry',NULL,'WATER','2026-03-11','2026-03-29 11:00:00',7000,8000,15000,'OPEN'),
('CLM-TXN-17','TPA_FEED','TPA-CLM-1012','PLM-2026-00112','A-110','SoCal Medical Plaza','95-4561234','EQ','2026-03-14','2026-04-02 12:00:00',11000,14000,25000,'OPEN'),
('CLM-TXN-18','TPA_FEED','TPA-CLM-1013','PLM-2026-00113','A-120','Tampa Bay Marina',NULL,'WIND','2026-03-19','2026-04-04 15:00:00',8500,6500,15000,'OPEN'),
('CLM-TXN-19','TPA_FEED','TPA-CLM-1014','PLM-2026-00114','A-130','Delta Rice Silos','71-3332222','WIND','2026-03-29','2026-04-08 09:45:00',3500,4500,8000,'OPEN'),
('CLM-TXN-20','TPA_FEED','TPA-CLM-1015','PLM-2026-00115','A-140','Key West Resorts',NULL,'WIND','2026-04-03','2026-04-12 14:00:00',20000,30000,50000,'OPEN');

-- -----------------------------------------------------------------------------
-- 3. RAW_MGA_BORDEREAU (20 rows) + QUARANTINE VALIDATION
-- Includes: messy names, missing FEINs, and 2 intentional bad rows for quarantine!
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RAW_DB.INSURANCE.RAW_MGA_BORDEREAU (
    bordereau_row_id  STRING,
    source_system     STRING,
    policy_number     STRING,
    source_insured_id STRING,
    insured_name      STRING,
    fein              STRING,
    street_address    STRING,
    unit              STRING,
    city              STRING,
    state_code        STRING,
    zip5              STRING,
    broker_name       STRING,
    line_of_business  STRING,
    effective_date    DATE,
    written_premium   NUMBER(18,2)
);

INSERT INTO RAW_DB.INSURANCE.RAW_MGA_BORDEREAU VALUES
('BRD-01','MGA_BORDEREAU','PLM-2026-00100','MGA-77','Coastal Bakery','95-1112222','100 Harbor Blvd','Ste 101','San Diego','CA','92101','Pacific Specialty','COMMERCIAL_PROP','2026-01-06',12000),
('BRD-02','MGA_BORDEREAU','PLM-2026-00102','MGA-88','Coastal Marine',NULL,'100 Harbor Blvd','Ste 202','San Diego','CA','92101','Pacific Specialty Brokers','INLAND_MARINE','2026-01-08',18000),
('BRD-03','MGA_BORDEREAU','PLM-2026-00103','MGA-30','Pacific Sun Hospitality DBA',NULL,'450 Ocean Ave',NULL,'Santa Monica','CA','90401','Golden Gate Risk','EARTHQUAKE','2026-01-01',45000),
('BRD-04','MGA_BORDEREAU','PLM-2026-00104','MGA-40','Bayview Vineyards',NULL,'900 Napa Valley Rd',NULL,'Napa','CA','94558','Golden Gate Risk Advisors','EARTHQUAKE','2026-01-15',32000),
('BRD-05','MGA_BORDEREAU','PLM-2026-00105','MGA-50','Miami Palms Condo','59-2223333','2200 Collins Ave',NULL,'Miami Beach','FL','33139','Atlantic Coastal','COMMERCIAL_PROP','2026-02-01',64000),
('BRD-06','MGA_BORDEREAU','PLM-2026-00106','MGA-60','Sierra Timber',NULL,'120 Pine Ridge Way',NULL,'Truckee','CA','96161','PSB-SD','BUILDERS_RISK','2026-02-05',28000),
('BRD-07','MGA_BORDEREAU','PLM-2026-00107','MGA-70','Gulf Coast Logistics','76-7778888','500 Ship Channel Dr',NULL,'Houston','TX','77012','Atlantic Coastal Brokers','COMMERCIAL_PROP','2026-02-10',51000),
('BRD-08','MGA_BORDEREAU','PLM-2026-00108','MGA-80','Redwood Tech Campus',NULL,'1500 Sand Hill Rd','Bldg A','Menlo Park','CA','94025','Golden Gate Risk','EARTHQUAKE','2026-02-15',75000),
('BRD-09','MGA_BORDEREAU','PLM-2026-00109','MGA-90','Smith Roofing LLC','74-1110001','300 Congress Ave','Ste 400','Austin','TX','78701','Lone Star Specialty','BUILDERS_RISK','2026-02-20',19000),
('BRD-10','MGA_BORDEREAU','PLM-2026-00110','MGA-91','Smith Roofing Inc','74-9990009','300 Congress Ave','Ste 400','Austin','TX','78701','Lone Star Specialty','BUILDERS_RISK','2026-02-22',21000),
('BRD-11','MGA_BORDEREAU','PLM-2026-00111','MGA-100','Catalina Ferry Co',NULL,'10 Berth Way',NULL,'Long Beach','CA','90802','Pacific Specialty','INLAND_MARINE','2026-03-01',38000),
('BRD-12','MGA_BORDEREAU','PLM-2026-00112','MGA-110','SoCal Medical Plaza',NULL,'800 Wilshire Blvd',NULL,'Los Angeles','CA','90017','Pacific Specialty','EARTHQUAKE','2026-03-05',54000),
('BRD-13','MGA_BORDEREAU','PLM-2026-00113','MGA-120','Tampa Bay Marina','59-8884444','400 Bayshore Blvd',NULL,'Tampa','FL','33606','Atlantic Coastal','COMMERCIAL_PROP','2026-03-10',42000),
('BRD-14','MGA_BORDEREAU','PLM-2026-00114','MGA-130','Delta Rice Silos',NULL,'1200 River Rd',NULL,'Little Rock','AR','72202','Lone Star Specialty','COMMERCIAL_PROP','2026-03-28',26000),
('BRD-15','MGA_BORDEREAU','PLM-2026-00115','MGA-140','Key West Resorts',NULL,'1 Whitehead St',NULL,'Key West','FL','33040','Atlantic Coastal','COMMERCIAL_PROP','2026-04-01',82000),
('BRD-16','MGA_BORDEREAU','PLM-2026-00116','MGA-150','Big Sur Cliff Lodge','94-9998888','48000 Hwy 1',NULL,'Big Sur','CA','93920','Golden Gate Risk','COMMERCIAL_PROP','2026-04-05',47000),
('BRD-17','MGA_BORDEREAU','PLM-2026-00117','MGA-160','Coronado Yacht Club','95-0001122','1631 Strand Way',NULL,'Coronado','CA','92118','Pacific Specialty','INLAND_MARINE','2026-04-08',33000),
('BRD-18','MGA_BORDEREAU','PLM-2026-00118','MGA-170','Monterey Cannery Row','94-0002233','700 Cannery Row',NULL,'Monterey','CA','93940','Golden Gate Risk','COMMERCIAL_PROP','2026-04-10',29000),
-- 2 Intentional Bad Rows for External Data Contract Quarantine!
('BRD-BAD-1','MGA_BORDEREAU','BAD-POL-99','MGA-999','Unknown Partner',NULL,'Unknown',NULL,'NA','XX','00000','Unknown','UNKNOWN_LOB','2026-04-10',0),
('BRD-BAD-2','MGA_BORDEREAU','PLM-2026-00199','MGA-998',NULL,NULL,'999 Missing Name St',NULL,'Miami','FL','33139','Atlantic Coastal','COMMERCIAL_PROP','2026-04-11',99999999);

-- Quarantine table enforcing contracts/mga_bordereau_spec.yaml
CREATE OR REPLACE TABLE RAW_DB.QUARANTINE.BORDEREAU_ERRORS AS
SELECT
    *,
    CASE
        WHEN insured_name IS NULL THEN 'CONTRACT_VIOLATION: insured_name cannot be NULL'
        WHEN line_of_business NOT IN ('COMMERCIAL_PROP','EARTHQUAKE','INLAND_MARINE','BUILDERS_RISK')
          THEN 'CONTRACT_VIOLATION: invalid line_of_business'
        WHEN written_premium = 0 OR written_premium > 10000000
          THEN 'CONTRACT_VIOLATION: written_premium out of bounds'
        ELSE 'UNKNOWN_ERROR'
    END AS quarantine_reason,
    CURRENT_TIMESTAMP() AS quarantined_at
FROM RAW_DB.INSURANCE.RAW_MGA_BORDEREAU
WHERE insured_name IS NULL
   OR line_of_business NOT IN ('COMMERCIAL_PROP','EARTHQUAKE','INLAND_MARINE','BUILDERS_RISK')
   OR written_premium = 0
   OR written_premium > 10000000;

-- -----------------------------------------------------------------------------
-- 4. RAW_UNSTRUCTURED_DOCS (12 rows) - Loss Runs, Submissions, Endorsements
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE RAW_DB.INSURANCE.RAW_UNSTRUCTURED_DOCS (
    doc_id         STRING,
    doc_type       STRING, -- 'LOSS_RUN_PDF' | 'SUBMISSION_EMAIL' | 'ENDORSEMENT' | 'CLAIM_NOTE'
    policy_number  STRING,
    insured_name   STRING,
    doc_text       STRING,
    created_at     TIMESTAMP_NTZ
);

INSERT INTO RAW_DB.INSURANCE.RAW_UNSTRUCTURED_DOCS VALUES
('DOC-01','LOSS_RUN_PDF','PLM-2026-00100','Coastal Bakery LLC','PRIOR CARRIER LOSS RUN SUMMARY (2023-2025). Claim #LR-881: Loss Date 2024-11-12, Pipe Burst Water Damage, Paid $4,200, Reserve $0, Total Incurred $4,200, Status CLOSED. Summary Total Incurred: $4,200.','2026-01-03 10:00:00'),
('DOC-02','ENDORSEMENT','PLM-2026-00100','Coastal Bakery LLC','ENDORSEMENT #02: Earthquake Sprinkler Leakage & Shake Sublimit added at $1,000,000 with $50,000 deductible effective 2026-03-15.','2026-03-12 14:30:00'),
('DOC-03','SUBMISSION_EMAIL','PLM-2026-00105','Miami Palms Condo Assoc','Broker submission from Atlantic Coastal: 12-story oceanfront condo at 2200 Collins Ave, Miami Beach FL. Concrete construction built 1998, new impact-resistant roof 2022. Requesting $8M Named Windstorm limit with 5% hurricane deductible.','2026-01-22 09:15:00'),
('DOC-04','ENDORSEMENT','PLM-2026-00105','Miami Palms Condo Assoc','COASTAL WIND EXCLUSION & NAMED STORM DEDUCTIBLE: Named Windstorm coverage subject to 5% TIV minimum deductible ($500,000). Exterior cladding cosmetic damage excluded.','2026-02-01 08:00:00'),
('DOC-05','CLAIM_NOTE','PLM-2026-00103','Pacific Sun Hotels Inc','Adjuster Note 2026-03-05: Insured reported minor structural cracking following 4.8M Santa Monica seismic event on 2026-01-20. Engineering inspection confirms non-structural stucco & parapet repair. Initial reserve $18,000.','2026-03-05 12:30:00'),
('DOC-06','LOSS_RUN_PDF','PLM-2026-00108','Redwood Tech Campus LP','LOSS RUN EXTRACT: 1) Claim #RT-201, Loss Date 2023-08-19, Electrical Fire, Paid $18,500, Reserve $0, Status CLOSED. 2) Claim #RT-202, Loss Date 2025-01-10, Water Intrusion, Paid $6,500, Reserve $0, Status CLOSED. Summary Total Incurred: $25,000.','2026-02-10 11:00:00'),
('DOC-07','SUBMISSION_EMAIL','PLM-2026-00106','Sierra Timber Builders','Builders Risk submission for 18-unit timber-frame mountain townhomes in Truckee CA. High wildfire WUI zone; site has 24/7 perimeter cameras and defensible space cleared 100ft.','2026-02-02 14:00:00'),
('DOC-08','ENDORSEMENT','PLM-2026-00107','Gulf Coast Logistics Corp','FLOOD & STORM SURGE SUBLIMIT: Warehouse 500 Ship Channel Dr subject to $2,000,000 sublimit for storm surge; coastal wind exclusion applies to outdoor yard cranes.','2026-02-10 09:00:00'),
('DOC-09','CLAIM_NOTE','PLM-2026-00105','Miami Palms Condo Assoc','Adjuster Note 2026-03-10: Roof membrane uplift after squall line on 2026-02-22. Contractor bid $38,500; subrogation against roofing vendor under review.','2026-03-10 10:00:00'),
('DOC-10','SUBMISSION_EMAIL','PLM-2026-00115','Key West Resorts Ltd','Renewal submission for Key West oceanfront resort. TIV increased to $18M. Prior carrier exited FL coastal wind; broker requesting E&S wind & flood wrap.','2026-03-28 16:00:00'),
('DOC-11','ENDORSEMENT','PLM-2026-00116','Big Sur Cliff Lodge','WILDFIRE PROTECTIVE SAFEGUARD ENDORSEMENT: Coverage conditioned on maintaining operational exterior roof sprinklers and 100ft brush clearance.','2026-04-02 17:00:00'),
('DOC-12','CLAIM_NOTE','PLM-2026-00111','Catalina Island Ferry Co','Marine surveyor report: Dockside hull abrasion during high swell on 2026-03-11. Dry-dock repair estimate $15,000.','2026-03-29 11:30:00');
