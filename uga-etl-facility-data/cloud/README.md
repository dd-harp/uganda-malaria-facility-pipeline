# Cloud Deployment Guide

Automated DHIS2 data pipeline using Google Cloud Run Jobs and Cloud Scheduler.

## Architecture

```
Cloud Scheduler (cron)
    │
    ├── Weekly: Every Tuesday 06:00 UTC
    │     └── Cloud Run Job: dhis-etl-weekly
    │           ├── cloud_update_weekly.R    (DHIS2 → BigQuery raw)
    │           └── cloud_clean_aggregate_weekly.R (raw → clean in BigQuery)
    │
    └── Monthly: 5th of each month 06:00 UTC
          └── Cloud Run Job: dhis-etl-monthly
                ├── cloud_update_monthly.R
                └── cloud_clean_aggregate_monthly.R
```

## Prerequisites

1. **GCP Project**: `uganda-malaria` with billing enabled
2. **APIs enabled**:
   ```bash
   gcloud services enable \
     run.googleapis.com \
     cloudscheduler.googleapis.com \
     secretmanager.googleapis.com \
     bigquery.googleapis.com \
     artifactregistry.googleapis.com
   ```
3. **BigQuery dataset**: `uga_facility_data` (created by `migrate_to_bigquery.R`)
4. Images are built on Cloud Build by `cloud/build.sh`; no local Docker is needed

## Setup Steps

### 1. Store DHIS2 credentials
```bash
cd cloud/
./setup_secrets.sh
```

### 2. Initialize BigQuery tables
```r
# Run locally with BigQuery access
library(ramptools)
bq_init_tables(frequency = "both")
```

### 3. Migrate existing data (one-time)
```r
# Run locally with access to Box SQLite files
source("scripts/migrate_to_bigquery.R")
```

### 4. Deploy Cloud Run Jobs + Scheduler
```bash
cd cloud/
./deploy.sh
```

### 5. Updating the deployed code

Build from a pushed commit with `bash cloud/build.sh [<commit>]` (repo root). It builds
`git archive <commit>` on Cloud Build, records the commit and branch in the image
(`GIT_COMMIT`, `GIT_BRANCH`), and tags the image with the short hash. Point both jobs at
it with `gcloud run jobs update <job> --image=<image> --region=us-central1`. Each new
row in `raw_<freq>_version_metadata` then names the commit that produced it.

The image installs R packages at the exact versions in `renv.lock` (ramptools at its
tagged release) with `renv::restore()`, so rebuilding a commit rebuilds its environment.
To change a package version, update `renv.lock` in a commit of its own. Each cleaning run
appends a row to `clean_run_metadata` (time, raw-data version read, commit, R and key
package versions, `renv.lock` checksum), which together with that commit's `renv.lock`
identifies everything needed to regenerate a clean table from the raw tables.

## Manual Execution

```bash
# Run monthly pipeline now
gcloud run jobs execute dhis-etl-monthly --region=us-central1

# Run weekly pipeline now
gcloud run jobs execute dhis-etl-weekly --region=us-central1
```

## Monitoring

```bash
# View recent job executions
gcloud run jobs executions list --job=dhis-etl-monthly --region=us-central1

# View logs
gcloud logging read 'resource.type="cloud_run_job"' --limit=50 --format=json
```

## Downstream: Outbreak Shiny App

The outbreak detection Shiny app (`outbreak/outbreak_detection/app.R`) reads
clean monthly + weekly data directly from BigQuery on startup via
`load_data.R`, computes the outbreak index, and falls back to the bundled
`data.rds` if BigQuery is unreachable. shinyapps.io restarts the container
after idle timeout, so each restart picks up the latest BigQuery data. To
force a refresh, restart the app from the shinyapps.io dashboard.

The service account key (`outbreak/outbreak_detection/sa-key.json`) must be
bundled with the deployed app. It needs `bigquery.dataViewer` and
`bigquery.jobUser` roles on the `uganda-malaria` project.

### Conditional clean / staleness recovery

Both pipeline orchestrators (`cloud_pipeline_monthly.R`,
`cloud_pipeline_weekly.R`) run the clean/aggregate step when any of:

  - the update step appended new raw rows, OR
  - `FORCE_CLEAN=true`, OR
  - clean tables are stale relative to raw: max raw period > max clean
    period, an indicator with raw data is missing from clean, or raw was
    appended to after the live clean table was last replaced
    (`R/clean_staleness.R`). The last check is what catches a retry after an
    attempt that appended raw and then failed in clean.

The staleness check ensures a failed previous attempt — e.g. an OOM or task
timeout during imputation — gets retried on the next scheduled run rather
than being masked by "no new raw data" on the retry. Clean seeds
`clean_<freq>_staging_data` and `imputed_<freq>_staging_facility_data` as
empty copies of the live tables (so they carry the live schema, including the
`dhis_id`/`version`/`timestamp` columns only the non-imputed codes fill),
appends one indicator at a time, and replaces the live tables only
after every indicator is written (`R/bq_staging.R`), so a run that dies
part-way leaves the live tables as they were. Checking every indicator, not
just the max period, is a second guard against a partially written table.

A failed DHIS2 pull (server unreachable, server error, or rejected
credentials; see `R/dhis_connection.R`) does not stop the clean step, but
the execution exits non-zero at the end so Cloud Run marks it failed.

## Cost Estimates

- **Cloud Run Jobs**: ~$0.10/run (4 CPU, 8 GB monthly / 16 GB weekly; about 30-90 min when the clean tables are rebuilt)
- **BigQuery Storage**: ~$0.02/GB/month (dataset is <1 GB)
- **BigQuery Queries**: Free tier covers ~1 TB/month
- **Cloud Scheduler**: Free for up to 3 jobs
- **Estimated monthly**: < $5/month
