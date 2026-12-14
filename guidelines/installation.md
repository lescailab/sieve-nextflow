# Installation

The pipeline can run with containers, Conda/Mamba environments, or software already available on the execution host. Containers are the most reproducible route for normal users.

## Required runtime

The pipeline manifest declares:

```text
nextflowVersion = !>=25.10.0
```

Install a compatible Nextflow release before running the pipeline. The pipeline is tested on Nextflow 25.10.0 and on the latest Nextflow release.

## Nextflow plugin

`nextflow.config` enables:

```groovy
plugins {
    id 'nf-schema@2.5.1'
}
```

The plugin validates parameters against `nextflow_schema.json` and renders the help text.

## Software dependencies

Local SIEVE modules define both:

- `conda "${moduleDir}/environment.yml"`
- a container image pinned as `ghcr.io/lescailab/sieve-container:1e0bcf9c7cb1e7c8`

Use one of the software profiles:

```bash
-profile docker
-profile singularity
-profile apptainer
-profile conda
-profile mamba
```

Training-heavy modules are labelled `process_gpu`. The `gpu` profile adds GPU runtime options and sets accelerators for GPU-aware execution.

## GPU expectation

The pipeline default is:

```text
--train_device cuda
```

For GPU container runs:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile docker,gpu \
  --vcf /path/to/data.vcf.gz \
  --phenotypes /path/to/phenotypes.tsv \
  --genome_build GRCh37 \
  --outdir results
```

For CPU trials:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile docker \
  --vcf /path/to/data.vcf.gz \
  --phenotypes /path/to/phenotypes.tsv \
  --genome_build GRCh37 \
  --train_device cpu \
  --outdir results
```

## Repository maintenance environment

In this repository, Nextflow-related tooling is expected to run through the Conda environment named `nf-core_3.5.2`:

```bash
conda run -n nf-core_3.5.2 nextflow run . -profile test -stub-run --outdir results_stub
conda run -n nf-core_3.5.2 nf-test test
conda run -n nf-core_3.5.2 nf-core pipelines lint
```

This is a contributor/development convention, not a requirement for external users who already have a compatible Nextflow installation.

## Building these guidelines

The guidelines use Material for MkDocs. Install it in a documentation environment:

```bash
pip install mkdocs-material
```

Preview the site from the repository root (`mkdocs.yml` lives at the repo root and is configured with `docs_dir: guidelines/`):

```bash
mkdocs serve
```

The local `nf-core_3.5.2` environment used for pipeline tooling does not currently provide `mkdocs`.
