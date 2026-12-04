# Reproducibility

Reproducibility comes from pinning the pipeline revision, recording parameters, using containers or fixed environments, and preserving execution reports.

## Pin the pipeline revision

`-r` with a release tag selects a fixed revision of the pipeline:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.0.1 \
  -profile docker,gpu \
  -params-file params.yml
```

`-r dev` selects the development branch, which moves as commits are merged. To run a development revision reproducibly, give the full commit SHA:

```bash
nextflow run lescailab/sieve-nextflow \
  -r <commit-sha> \
  -profile docker,gpu \
  -params-file params.yml
```

Record that SHA alongside the results. For a local checkout, record the checked-out Git commit used for the run.

## Use parameter files

Keep run parameters in YAML or JSON:

```yaml
vcf: /path/to/data.vcf.gz
phenotypes: /path/to/phenotypes.tsv
genome_build: GRCh38
pca_lrld_file: /path/to/long_range_ld_grch38.txt
cohort_id: cohort_a
outdir: results
train_device: cuda
```

Do not commit real paths or private cohort identifiers. Use local, ignored parameter files for execution-specific values.

## Preserve pipeline info

The pipeline writes:

```text
pipeline_info/params_<timestamp>.json
pipeline_info/nf_core_sieve_software_versions.yml
pipeline_info/execution_trace_<timestamp>.txt
pipeline_info/execution_report_<timestamp>.html
pipeline_info/execution_timeline_<timestamp>.html
pipeline_info/pipeline_dag_<timestamp>.html
```

These files document runtime parameters, software versions, process timing, and task-level execution status.

## Containers and environments

Local modules point to a pinned container image:

```text
ghcr.io/lescailab/sieve-container:e8927b0fa4e8ff4f
```

Use a container profile for portable execution:

```bash
-profile docker,gpu
```

or:

```bash
-profile apptainer,gpu
```

Conda and Mamba profiles are also defined, but container execution is easier to reproduce across systems when the image is available.

## Randomness

Relevant defaults:

| Parameter | Default |
| --- | --- |
| `--train_seed` | `42` |
| `--null_seed` | `42` |
| `--null_bootstrap` | `1000` |

Keep these values fixed when comparing runs.

## Resume behaviour

Nextflow `-resume` can reuse previous task outputs:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.0.1 \
  -profile docker,gpu \
  -params-file params.yml \
  -resume
```

Use `-resume` only when the work directory is preserved and the command still describes the same intended analysis.

## Hidden reproducibility risks

- Validation references can be downloaded automatically when none are supplied. For fixed analyses, provide versioned local reference files with `--clinvar_tsv`, `--gwas_tsv`, and `--go_mapping_json`.
- `--publish_dir_mode move` can remove files from work directories. The default is `copy`.
- CPU and GPU training may not produce identical floating-point behaviour.
- `--execute_step` can alter which upstream channels are created and therefore which outputs exist.
