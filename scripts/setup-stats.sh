#!/usr/bin/env bash
# Set up download stats in BigQuery (docs/DEPLOY.md, step 8). Safe to re-run:
# each step is skipped if it's already done.
#
#   scripts/setup-stats.sh PROJECT_ID [REGION]
#
# Needs gcloud and bq signed in as a project owner (Cloud Shell is), and
# Python with google-cloud-bigquery (pip install -r requirements.txt).
set -euo pipefail

P="${1:?usage: scripts/setup-stats.sh PROJECT_ID [REGION]}"
REGION="${2:-us-central1}"
DS=bucketcast_logs
SINK=bucketcast-downloads
ADMIN="bucketcast-admin@${P}.iam.gserviceaccount.com"
PY="${PYTHON:-python3}"

echo "== Dataset ${P}:${DS} (${REGION})"
if bq --project_id="$P" show --dataset "${P}:${DS}" >/dev/null 2>&1; then
  echo "   already exists"
else
  # Download records older than 400 days are dropped automatically.
  bq --project_id="$P" --location="$REGION" mk --dataset \
     --default_partition_expiration=34560000 "${P}:${DS}"
fi

echo "== Log sink ${SINK}"
if gcloud logging sinks describe "$SINK" --project="$P" >/dev/null 2>&1; then
  echo "   already exists"
else
  gcloud logging sinks create "$SINK" \
    "bigquery.googleapis.com/projects/${P}/datasets/${DS}" \
    --project="$P" --use-partitioned-tables \
    --log-filter='jsonPayload.event="bucketcast.download"'
fi
WRITER="$(gcloud logging sinks describe "$SINK" --project="$P" --format='value(writerIdentity)')"
echo "   writes as ${WRITER}"

echo "== Dataset access: the sink may write, the admin may read"
"$PY" - "$P" "$DS" "${WRITER#serviceAccount:}" "$ADMIN" <<'EOF'
import sys
from google.cloud import bigquery

project, dataset, writer, admin = sys.argv[1:]
client = bigquery.Client(project=project)
ds = client.get_dataset(f"{project}.{dataset}")
entries = list(ds.access_entries)
changed = False
# WRITER and READER are the dataset-level forms of BigQuery Data Editor and
# BigQuery Data Viewer.
for role, email in (("WRITER", writer), ("READER", admin)):
    if any(e.role == role and e.entity_id == email for e in entries):
        print(f"   {email}: {role} already")
        continue
    entries.append(bigquery.AccessEntry(role, "userByEmail", email))
    print(f"   {email}: {role} added")
    changed = True
if changed:
    ds.access_entries = entries
    client.update_dataset(ds, ["access_entries"])
EOF

echo "== The admin may run queries (billed to the project)"
gcloud projects add-iam-policy-binding "$P" \
  --member="serviceAccount:${ADMIN}" --role=roles/bigquery.jobUser \
  --condition=None --quiet >/dev/null
echo "   roles/bigquery.jobUser granted"

cat <<EOF

Done. Next:
  1. Turn on "Count downloads" in the show's settings and save.
  2. Play an episode from the show page.
  3. Within a minute or two, find the table name with:
       bq ls ${P}:${DS}
     and set it in admin.yaml as
       BUCKETCAST_STATS_BQ_TABLE: "${P}.${DS}.TABLE"
     then redeploy the admin:  gcloud app deploy admin.yaml
EOF
