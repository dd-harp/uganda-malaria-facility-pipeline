# Uganda malaria facility-data pipeline

Code for *Data processing pipelines and tools for routine health facility malaria surveillance in Uganda*
(Malaria Journal, under review; preprint: [medRxiv, doi:10.64898/2026.07.22.26357569](https://doi.org/10.64898/2026.07.22.26357569)).

The system downloads malaria indicators from Uganda's national DHIS2, cleans them, and stores the original and
cleaned values in a versioned database. This repository holds its three components as they were run for the paper.

| Folder | What it is | Source |
|---|---|---|
| [`ramptools/`](ramptools) | R package: reference tables (indicator crosswalk, location hierarchy, health facility attributes, boundary maps) and database functions | `ramptools` 0.2.0 (`1dc9366`) |
| [`uga-etl-facility-data/`](uga-etl-facility-data) | The pipeline: download from DHIS2, cleaning (completeness, outliers, imputation, consistency checks), aggregation, loading to BigQuery, outbreak indices, and the Cloud Run deployment | `e369005` |
| [`outbreak/`](outbreak) | Shiny dashboard showing the district outbreak indices | `e7802f0` |

The commits in the Source column are from the development repositories: `ramptools` and `outbreak` are also published at [dd-harp/ramptools](https://github.com/dd-harp/ramptools) and [dd-harp/outbreak](https://github.com/dd-harp/outbreak); the `uga-etl-facility-data` development repository is private. Download and cleaning records written by the pipeline name commits of that development repository; `e369005` is the commit this folder was taken from.

## Installing `ramptools`

```r
remotes::install_github("dd-harp/uganda-malaria-facility-pipeline", subdir = "ramptools")
```

The pipeline's `renv.lock` (and so its Docker image) installs `ramptools` 0.2.0 from [dd-harp/ramptools](https://github.com/dd-harp/ramptools) at tag `v0.2.0`; the code in `ramptools/` is that release, with corrected package documentation.

## Data

No surveillance data are included. The pipeline reads from Uganda's national DHIS2, operated by the Ministry of Health;
access is granted by the Ministry, and credentials are supplied at run time and never stored here. The cleaned
database is not public. `ramptools` contains reference tables describing the health system (DHIS2 indicators,
administrative units and health facilities) that the code needs to run, and no reported values.

## License

MIT (see `LICENSE`; each component also carries its own licence file).

## Citation

Carter A, et al. Data processing pipelines and tools for routine health facility malaria surveillance in Uganda.
medRxiv 2026. https://doi.org/10.64898/2026.07.22.26357569
