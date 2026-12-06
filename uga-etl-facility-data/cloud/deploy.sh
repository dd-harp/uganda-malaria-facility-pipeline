#!/bin/bash
# Deploy Cloud Run Jobs and Cloud Scheduler for automated DHIS2 data pipeline
#
# Prerequisites:
#   1. gcloud CLI authenticated: gcloud auth login
#   2. GCP project set: gcloud config set project uganda-malaria
#   3. APIs enabled: Cloud Run, Cloud Scheduler, Secret Manager, BigQuery, Artifact Registry
#   4. DHIS2 credentials stored in Secret Manager (see setup_secrets.sh)
#
# Usage:
#   ./deploy.sh

set -euo pipefail

PROJECT_ID="uganda-malaria"
REGION="us-central1"
REPO="dhis-etl"

# Service account for Cloud Run Jobs
SA_NAME="dhis-etl-runner"
SA_EMAIL="${SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

echo "=== Step 1: Create Artifact Registry repo (if needed) ==="
gcloud artifacts repositories describe "${REPO}" \
  --location="${REGION}" --project="${PROJECT_ID}" 2>/dev/null || \
gcloud artifacts repositories create "${REPO}" \
  --repository-format=docker \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --description="DHIS2 ETL pipeline images"

echo "=== Step 2: Build and push Docker image ==="
# cloud/build.sh builds the pushed HEAD commit on Cloud Build, records the commit in
# the image and tags it with the short hash (no local Docker needed).
cd "$(dirname "$0")"
IMAGE_URI="$(bash build.sh HEAD | awk '/^Built /{print $2}')"
[ -n "${IMAGE_URI}" ] || { echo "Image build failed" >&2; exit 1; }
echo "Image: ${IMAGE_URI}"

echo "=== Step 3: Create service account (if needed) ==="
gcloud iam service-accounts describe "${SA_EMAIL}" --project="${PROJECT_ID}" 2>/dev/null || \
gcloud iam service-accounts create "${SA_NAME}" \
  --display-name="DHIS ETL Cloud Run Jobs" \
  --project="${PROJECT_ID}"

# Grant BigQuery and Secret Manager access
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/bigquery.dataEditor" --quiet

gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/bigquery.jobUser" --quiet

gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/secretmanager.secretAccessor" --quiet

echo "=== Step 4: Create Cloud Run Jobs ==="

# Clean rebuilds every indicator from 2015 and takes ~85 min weekly after a
# gap; at 3600s it timed out part-way (2026-10-22) and left clean incomplete.
# -- Monthly Update + Clean Job --
gcloud run jobs create dhis-etl-monthly \
  --image="${IMAGE_URI}" \
  --region="${REGION}" \
  --project="${PROJECT_ID}" \
  --service-account="${SA_EMAIL}" \
  --memory="8Gi" \
  --cpu="4" \
  --max-retries=1 \
  --task-timeout="10800s" \
  --set-secrets="DHIS2_USERNAME=dhis2-username:latest,DHIS2_PASSWORD=dhis2-password:latest,DHIS2_BASE_URL=dhis2-base-url:latest" \
  --command="Rscript" \
  --args="-e,source('scripts/cloud_pipeline_monthly.R')" \
  2>/dev/null || \
gcloud run jobs update dhis-etl-monthly \
  --image="${IMAGE_URI}" \
  --region="${REGION}" \
  --project="${PROJECT_ID}" \
  --service-account="${SA_EMAIL}" \
  --memory="8Gi" \
  --cpu="4" \
  --max-retries=1 \
  --task-timeout="10800s" \
  --set-secrets="DHIS2_USERNAME=dhis2-username:latest,DHIS2_PASSWORD=dhis2-password:latest,DHIS2_BASE_URL=dhis2-base-url:latest" \
  --command="Rscript" \
  --args="-e,source('scripts/cloud_pipeline_monthly.R')"

# -- Weekly Update + Clean Job --
gcloud run jobs create dhis-etl-weekly \
  --image="${IMAGE_URI}" \
  --region="${REGION}" \
  --project="${PROJECT_ID}" \
  --service-account="${SA_EMAIL}" \
  --memory="16Gi" \
  --cpu="4" \
  --max-retries=1 \
  --task-timeout="10800s" \
  --set-secrets="DHIS2_USERNAME=dhis2-username:latest,DHIS2_PASSWORD=dhis2-password:latest,DHIS2_BASE_URL=dhis2-base-url:latest" \
  --set-env-vars="FORCE_CLEAN=false" \
  --command="Rscript" \
  --args="-e,source('scripts/cloud_pipeline_weekly.R')" \
  2>/dev/null || \
gcloud run jobs update dhis-etl-weekly \
  --image="${IMAGE_URI}" \
  --region="${REGION}" \
  --project="${PROJECT_ID}" \
  --service-account="${SA_EMAIL}" \
  --memory="16Gi" \
  --cpu="4" \
  --max-retries=1 \
  --task-timeout="10800s" \
  --set-secrets="DHIS2_USERNAME=dhis2-username:latest,DHIS2_PASSWORD=dhis2-password:latest,DHIS2_BASE_URL=dhis2-base-url:latest" \
  --set-env-vars="FORCE_CLEAN=false" \
  --command="Rscript" \
  --args="-e,source('scripts/cloud_pipeline_weekly.R')"

echo "=== Step 5: Create Cloud Scheduler jobs ==="

# Monthly job: runs on the 5th of every month at 06:00 UTC
gcloud scheduler jobs create http dhis-etl-monthly-schedule \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --schedule="0 6 5 * *" \
  --time-zone="UTC" \
  --uri="https://${REGION}-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/${PROJECT_ID}/jobs/dhis-etl-monthly:run" \
  --http-method=POST \
  --oauth-service-account-email="${SA_EMAIL}" \
  --description="Monthly DHIS2 data refresh" \
  2>/dev/null || \
gcloud scheduler jobs update http dhis-etl-monthly-schedule \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --schedule="0 6 5 * *" \
  --time-zone="UTC" \
  --uri="https://${REGION}-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/${PROJECT_ID}/jobs/dhis-etl-monthly:run" \
  --http-method=POST \
  --oauth-service-account-email="${SA_EMAIL}" \
  --description="Monthly DHIS2 data refresh"

# Weekly job: runs every Tuesday at 06:00 UTC
gcloud scheduler jobs create http dhis-etl-weekly-schedule \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --schedule="0 6 * * 2" \
  --time-zone="UTC" \
  --uri="https://${REGION}-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/${PROJECT_ID}/jobs/dhis-etl-weekly:run" \
  --http-method=POST \
  --oauth-service-account-email="${SA_EMAIL}" \
  --description="Weekly DHIS2 data refresh" \
  2>/dev/null || \
gcloud scheduler jobs update http dhis-etl-weekly-schedule \
  --location="${REGION}" \
  --project="${PROJECT_ID}" \
  --schedule="0 6 * * 2" \
  --time-zone="UTC" \
  --uri="https://${REGION}-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/${PROJECT_ID}/jobs/dhis-etl-weekly:run" \
  --http-method=POST \
  --oauth-service-account-email="${SA_EMAIL}" \
  --description="Weekly DHIS2 data refresh"

echo ""
echo "=== Deployment complete ==="
echo ""
echo "Cloud Run Jobs:"
echo "  - dhis-etl-monthly  (runs 5th of each month at 06:00 UTC)"
echo "  - dhis-etl-weekly   (runs every Tuesday at 06:00 UTC)"
echo ""
echo "To run manually:"
echo "  gcloud run jobs execute dhis-etl-monthly --region=${REGION}"
echo "  gcloud run jobs execute dhis-etl-weekly  --region=${REGION}"
echo ""
echo "To view logs:"
echo "  gcloud logging read 'resource.type=\"cloud_run_job\"' --limit=50"
