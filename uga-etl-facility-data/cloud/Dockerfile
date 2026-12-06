# R environment for DHIS2 ETL pipeline
# Used by Cloud Run Jobs for automated data refreshes

FROM rocker/r-ver:4.3.2

# System dependencies + Google Cloud SDK (for gsutil)
RUN apt-get update && apt-get install -y --no-install-recommends \
    libcurl4-openssl-dev \
    libssl-dev \
    libxml2-dev \
    libgit2-dev \
    libsqlite3-dev \
    libfreetype6-dev \
    libharfbuzz-dev \
    libfribidi-dev \
    libfontconfig1-dev \
    libtiff-dev \
    libpng-dev \
    git \
    apt-transport-https \
    ca-certificates \
    gnupg \
    curl \
    && echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
       > /etc/apt/sources.list.d/google-cloud-sdk.list \
    && curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
       | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg \
    && apt-get update && apt-get install -y --no-install-recommends google-cloud-cli \
    && rm -rf /var/lib/apt/lists/*

# Install the R packages at the exact versions in renv.lock (ramptools at its
# tagged release), so an image rebuilt from the same commit runs the same code.
# renv::restore() stops the build if any package fails to install.
COPY renv.lock /app/renv.lock
RUN R -e 'install.packages("renv", repos = "https://cloud.r-project.org")' \
 && R -e 'renv::restore(lockfile = "/app/renv.lock", library = .libPaths()[1], prompt = FALSE)'

# Copy ETL code
WORKDIR /app
COPY R/ R/
COPY scripts/ scripts/
COPY tables/ tables/

# Commit the image was built from, recorded in the version metadata
# (R/provenance.R). Set by cloud/build.sh; there is no .git in the image.
ARG GIT_COMMIT=unknown
ARG GIT_BRANCH=unknown
ENV GIT_COMMIT=${GIT_COMMIT} GIT_BRANCH=${GIT_BRANCH}

# Default: run the monthly pipeline (update → conditional clean → diagnostics)
# Override CMD at deploy time for weekly or other scripts
CMD ["Rscript", "-e", "source('scripts/cloud_pipeline_monthly.R')"]
