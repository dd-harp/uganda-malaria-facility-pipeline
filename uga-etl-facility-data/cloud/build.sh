#!/usr/bin/env bash
# Build the pipeline image from a pushed commit, with that commit recorded in the
# image (GIT_COMMIT / GIT_BRANCH, read by R/provenance.R), tagged with its short hash.
#
# Usage (from the repo root): bash cloud/build.sh [<commit-ish>]   # default HEAD
# Then point the jobs at the printed image:
#   gcloud run jobs update dhis-etl-weekly  --image=<image> --region=us-central1
#   gcloud run jobs update dhis-etl-monthly --image=<image> --region=us-central1
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-uganda-malaria}"
REGION="${REGION:-us-central1}"
REPO="${REPO:-dhis-etl}"
REF="${1:-HEAD}"

SHA="$(git rev-parse "$REF^{commit}")"
SHORT="$(git rev-parse --short "$SHA")"
git fetch -q origin
REMOTES="$(git branch -r --contains "$SHA" --format='%(refname:short)')"
if [ -z "$REMOTES" ]; then
  echo "Commit $SHORT is not on any origin branch; push it first." >&2
  exit 1
fi
if echo "$REMOTES" | grep -qx "origin/main"; then BRANCH="main"
else BRANCH="$(echo "$REMOTES" | head -1 | sed 's#^origin/##')"; fi

IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPO}/dhis-etl:${SHORT}"
CTX="$(mktemp -d)"
trap 'rm -rf "$CTX"' EXIT
# In the publication repository the pipeline is the uga-etl-facility-data/ folder;
# in the development repository it is the repository root.
if git cat-file -e "$SHA:uga-etl-facility-data/Dockerfile" 2>/dev/null; then
  git archive "$SHA" uga-etl-facility-data | tar -x --strip-components=1 -C "$CTX"
else
  git archive "$SHA" | tar -x -C "$CTX"
fi
cat > "$CTX/cloudbuild.yaml" <<YAML
steps:
- name: gcr.io/cloud-builders/docker
  args: [build, --no-cache, --build-arg, GIT_COMMIT=${SHA}, --build-arg, GIT_BRANCH=${BRANCH}, -t, ${IMAGE}, .]
images: [${IMAGE}]
timeout: 3600s
YAML
gcloud builds submit "$CTX" --config "$CTX/cloudbuild.yaml" \
  --project "$PROJECT_ID" --region "$REGION"
echo "Built ${IMAGE} (commit ${SHA}, branch ${BRANCH})"
