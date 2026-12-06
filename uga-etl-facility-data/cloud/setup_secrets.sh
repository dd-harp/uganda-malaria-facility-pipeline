#!/bin/bash
# Store DHIS2 credentials in Google Secret Manager
#
# Run this once before deploying Cloud Run Jobs.
# You'll be prompted to enter each credential value.
#
# Usage:
#   ./setup_secrets.sh

set -euo pipefail

PROJECT_ID="uganda-malaria"

echo "Setting up DHIS2 credentials in Secret Manager..."
echo "These will be injected as environment variables into Cloud Run Jobs."
echo ""

# DHIS2 Username
echo -n "Enter DHIS2 username: "
read -r DHIS2_USERNAME
echo -n "${DHIS2_USERNAME}" | gcloud secrets create dhis2-username \
  --data-file=- --project="${PROJECT_ID}" 2>/dev/null || \
echo -n "${DHIS2_USERNAME}" | gcloud secrets versions add dhis2-username \
  --data-file=- --project="${PROJECT_ID}"
echo "  ✓ dhis2-username stored"

# DHIS2 Password
echo -n "Enter DHIS2 password: "
read -rs DHIS2_PASSWORD
echo ""
echo -n "${DHIS2_PASSWORD}" | gcloud secrets create dhis2-password \
  --data-file=- --project="${PROJECT_ID}" 2>/dev/null || \
echo -n "${DHIS2_PASSWORD}" | gcloud secrets versions add dhis2-password \
  --data-file=- --project="${PROJECT_ID}"
echo "  ✓ dhis2-password stored"

# DHIS2 Base URL
echo -n "Enter DHIS2 base URL (e.g. https://hmis.health.go.ug/api/): "
read -r DHIS2_BASE_URL
echo -n "${DHIS2_BASE_URL}" | gcloud secrets create dhis2-base-url \
  --data-file=- --project="${PROJECT_ID}" 2>/dev/null || \
echo -n "${DHIS2_BASE_URL}" | gcloud secrets versions add dhis2-base-url \
  --data-file=- --project="${PROJECT_ID}"
echo "  ✓ dhis2-base-url stored"

echo ""
echo "All secrets stored. They will be injected into Cloud Run Jobs as:"
echo "  DHIS2_USERNAME, DHIS2_PASSWORD, DHIS2_BASE_URL"
