# uga-etl-facility-data

ETL pipeline for Uganda DHIS2 health facility data. Extracts malaria indicators from the DHIS2 API, detects outliers, imputes missing values, aggregates to administrative regions, and stores versioned clean data in **Google BigQuery**.

## Architecture

```
Uganda DHIS2 API (old: 2013-2019, new: 2020+)
    │
    ▼  [cloud_update_{frequency}.R]
BigQuery: raw_{frequency}_data (append-only, versioned)
    │
    ▼  [cloud_clean_aggregate_{frequency}.R]
    ├── Expand to full location × period grid
    ├── Filter on completeness (≥50%)
    ├── Outlier detection + imputation (forecast::tsclean)
    ├── Aggregate: facility → subcounty → DLG → district → region → national
    └── BigQuery: clean_{frequency}_data, imputed_{frequency}_facility_data
```

## Setup

### Local development

1. Copy `my_paths_template.yaml` → `my_paths.yaml` (gitignored) and fill in your local paths
2. Install dependencies: `renv::restore()`
3. Install ramptools from the `ramptools/` folder of this repository: `remotes::install_github("dd-harp/uganda-malaria-facility-pipeline", subdir = "ramptools")`
4. Place `dhis2_credentials.json` in the working directory

### Cloud (BigQuery)

1. Authenticate with GCP: `gcloud auth application-default login`
2. Run migration once: `source("scripts/migrate_to_bigquery.R")`
3. Automated runs use Cloud Run Jobs (see `cloud/` directory)

### Credentials
- **Local**: `dhis2_credentials.json` in the working directory (JSON with `old`/`new` DHIS instance configs)
- **Cloud**: DHIS2 credentials stored in Google Secret Manager, injected as environment variables

## Scripts

### Cloud scripts (BigQuery)
| Script | Purpose | Schedule |
|---|---|---|
| `scripts/cloud_update_weekly.R` | Pull last 5 weeks from DHIS2, diff & append to BigQuery | Weekly (Tuesdays) |
| `scripts/cloud_update_monthly.R` | Pull last 12 months from DHIS2, diff & append to BigQuery | Monthly (5th) |
| `scripts/cloud_clean_aggregate_weekly.R` | Outlier/impute/aggregate weekly data | After weekly update |
| `scripts/cloud_clean_aggregate_monthly.R` | Outlier/impute/aggregate monthly data | After monthly update |
| `scripts/migrate_to_bigquery.R` | One-time migration from SQLite to BigQuery | Run once |

### Legacy scripts (SQLite/Box)
| Script | Purpose |
|---|---|
| `scripts/create_{frequency}_db.R` | Initial database creation (historical) |
| `scripts/update_{frequency}_db.R` | Incremental update to SQLite on Box |
| `scripts/clean_aggregate_{frequency}.R` | Clean/aggregate from SQLite |

## Code structure

- `R/` — Reusable functions (outlier detection, aggregation, plotting, DHIS2 API)
- `scripts/` — Runnable pipelines (update, clean, migrate)
- `tables/` — Configuration CSVs (parent-child consistency rules)

## BigQuery Tables

All in dataset `uga_facility_data` under project `uganda-malaria`:

| Table | Type | Description |
|---|---|---|
| `raw_{freq}_data` | Append-only | Versioned raw DHIS2 pulls |
| `raw_{freq}_version_metadata` | Append-only | Provenance per version |
| `clean_{freq}_data` | Overwrite | Latest clean aggregated data |
| `imputed_{freq}_facility_data` | Overwrite | Facility-level imputed data |
| `inconsistency_{freq}` | Overwrite | Parent-child consistency violations flagged by each clean run (`tables/inconsistency_table.csv`) |
| `clean_run_metadata` | Append-only | One row per cleaning run: raw-data version read, commit, R and package versions |
| `outbreak_data` | Overwrite | Outbreak indices read by the outbreak dashboard (`../outbreak`) |

## Building and deploying

The cloud image installs R packages at the exact versions in `renv.lock`, with `ramptools` at a tagged release. Build an image from a pushed commit with `bash cloud/build.sh [<commit>]`, which records the commit in the image, and point the Cloud Run jobs at it (`cloud/README.md`). `cloud/deploy.sh` sets up a new project from scratch.

## Data access

The pipeline reads from Uganda's national DHIS2, which is operated by the Ministry of Health. No data or credentials are included in this repository: DHIS2 access is granted by the Ministry, and credentials are supplied at run time (`dhis2_credentials.json` locally, Google Secret Manager in the cloud). The BigQuery tables are not public.

## Related components

- `../ramptools`: reference tables (indicators, locations, facilities) and database functions used by this pipeline.
- `../outbreak`: the outbreak detection dashboard built on the cleaned data.

## Citation

Carter A, et al. Data processing pipelines and tools for routine health facility malaria surveillance in Uganda. medRxiv 2026. https://doi.org/10.64898/2026.07.22.26357569

## License

MIT; see `LICENSE`.

