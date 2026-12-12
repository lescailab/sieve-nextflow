# lescailab/sieve: Usage

This page lists the verified command-line interface exposed by `main.nf`, `nextflow.config`, `nextflow_schema.json`, and the SIEVE argument validator. For a deeper walk-through, see the [guidelines](../guidelines/running-the-pipeline.md).

## Execution entry point

Run a release with `nextflow run lescailab/sieve-nextflow -r 1.4.2`; `-r dev` runs the development branch, which changes between commits. From a local checkout, `nextflow run .` runs the revision currently checked out in that directory.

Verified smoke test:

```bash
nextflow run . \
  -profile test \
  -stub-run \
  --outdir results_stub
```

## Required inputs

The required inputs depend on the selected steps and any shortcut artefacts you provide.

The pipeline-level `--input` parameter is inherited from the nf-core template and is not consumed by this pipeline. Supply inputs through `--vcf` and `--phenotypes`; the pipeline does not support an input samplesheet. This parameter is unrelated to any internal input option exposed by the underlying SIEVE tools.

Raw-input mode requires:

| Parameter | Requirement |
| --- | --- |
| `--vcf` | Existing `.vcf.gz` file with matching `.vcf.gz.tbi` or `.vcf.gz.csi` index. |
| `--phenotypes` | Existing tab-separated file: two columns (sample ID, integer label `1` or `2`), no header row. The Nextflow layer checks only that the file exists; detailed parsing is performed by `sieve-preprocess`. |
| `--genome_build` | `GRCh37` or `GRCh38`. Default: `GRCh38`. |
| `--sex_map` or `--infer_sex true` | If `--sex_map` is absent, the pipeline must infer sex from `--vcf`. If `--infer_sex false`, `--sex_map` is required. |

Example raw-input command:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile docker,gpu \
  --vcf /path/to/data.vcf.gz \
  --phenotypes /path/to/phenotypes.tsv \
  --genome_build GRCh38 \
  --pca_lrld_file /path/to/long_range_ld_grch38.txt \
  --outdir results
```

## Sex handling

Default behaviour:

```bash
--infer_sex true
```

Provide recorded sex metadata only for concordance checking during sex inference:

```bash
--known_sex /path/to/known_sex.tsv
```

Skip sex inference with a prepared sex map:

```bash
--infer_sex false --sex_map /path/to/sample_sex.tsv
```

If both `--sex_map` and `--infer_sex true` are supplied, the pipeline uses `--sex_map` and logs a warning.

## Artefact shortcuts

These inputs skip upstream work when the selected steps can be satisfied from existing files:

| Parameter | Expected file | Effect |
| --- | --- | --- |
| `--preprocessed_data` | `.pt` | Skips VCF preprocessing. |
| `--best_params` | `.yaml` or `.yml` | Skips internal hyperparameter grid search. |
| `--pc_map` | `.tsv` | Skips PCA; makes the run PC-adjusted. |
| `--null_data` | `.pt` | Skips null creation, after the design check. |
| `--best_checkpoint` with `--checkpoint_config` | `.pt` plus `.yaml` or `.yml` | Skips CV checkpoint training and selection. Both parameters are required together. |

Example using downstream artefacts:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile docker,gpu \
  --preprocessed_data /path/to/preprocessed.pt \
  --run_pca false \
  --pc_map /path/to/pc_map.tsv \
  --sex_map /path/to/sample_sex.tsv \
  --best_checkpoint /path/to/best_model.pt \
  --checkpoint_config /path/to/config.yaml \
  --outdir results
```

## Population structure and the null

A run has one of two designs, fixed at launch and applied to every step.

- **PC-adjusted** (`--run_pca true`, the default, or `--pc_map`): principal components enter every training and explanation step as covariates, and the null dataset is permuted within strata of PC-based case propensity.
- **Unadjusted** (`--run_pca false` and no `--pc_map`): no step uses PCs, and the null is permuted without restriction.

No separate switch controls the null permutation, so the null always follows the covariates.

### PC source

With `--run_pca true` the pipeline computes the PCs from `--vcf` with PLINK2 2.0.0a6.9 (`PLINK2_EXOME_PCA`):

1. Import of autosomal biallelic ACGT SNVs, duplicate variant IDs removed.
2. Variant QC: `--geno 0.02 --maf 0.05 --hwe 1e-6 midp keep-fewhet`, excluding long-range LD regions (Anderson et al. 2010; Price et al. 2008).
3. Sample QC in a separate pass: `--mind 0.05`; the step stops if more than 20% of samples are removed.
4. LD pruning: `--indep-pairwise 50 5 0.2`.
5. Relatedness: `--king-cutoff 0.0884`.
6. PCA on the unrelated samples: `--pca 20 allele-wts` (`approx` above 5000 samples).
7. Projection of every sample that passes sample QC, related ones included, with `--score ... variance-standardize`.

`SIEVE_PC_TABLE` turns the projection into the table read by `--pc-map`: columns `sample_id`, `PC1`, ..., each PC centred and scaled to unit sample standard deviation, first `--num_pcs` columns kept. The thresholds are `--pca_maf`, `--pca_geno`, `--pca_mind` and `--pca_r2`. The built-in long-range LD list is in GRCh37 coordinates; other builds require `--pca_lrld_file`.

Samples removed by the sample QC (`--pca_mind`) have no PCs. The run stops and lists them, so that they are removed upstream or the threshold is changed. With `--pca_exclude_failed_samples` they are instead left out of the phenotype table before preprocessing, so they are absent from the tensor, the folds and the null; their IDs are published in `<cohort>/data/pca/<cohort>_samples_excluded_by_pca_qc.txt`.

With `--pc_map` the pipeline uses a table already computed, in the same format. `--run_pca` must then be `false`.

### Inputs allowed

| Start | PC source | Null | Allowed |
| --- | --- | --- | --- |
| `--vcf` | `--run_pca true` | created by the pipeline | yes |
| `--vcf` | `--pc_map` | created by the pipeline, or `--null_data` | yes |
| `--vcf` | none | created by the pipeline, or `--null_data` | yes |
| `--preprocessed_data` | `--pc_map` | created by the pipeline, or `--null_data` | yes |
| `--preprocessed_data` | none | created by the pipeline, or `--null_data` | yes |
| `--preprocessed_data` | `--run_pca true` | any | no: PLINK2 reads the VCF, not the tensor |
| any | `--run_pca true` | `--null_data` | no: a provided null is checked against the PC table it was stratified on |
| any | `--run_pca true` and `--pc_map` | any | no |

A run that starts from `--preprocessed_data` without `--vcf` also needs `--sex_map`, since sex inference reads the VCF.

### Provided null tensor

`--null_data` takes a null written by `sieve-create-null-baseline`. Before null training, `SIEVE_CHECK_NULL_DESIGN` stops the run unless:

- the file is a null baseline (`_null_baseline_metadata.is_null_baseline`);
- its sample IDs, their order and the case count equal those of the real tensor;
- in a PC-adjusted run, it was permuted within PC strata with `--num_pcs` PCs from the same `--pc_map` file (SHA-256 match);
- in an unadjusted run, it was permuted without restriction.

`null_design_check.tsv` lists each condition with the required and found values. With a provided null, `--null_seed` and `--null_n_strata` do not apply.

### Tensor-only route

The VCF can stay on the machine where it was produced. Run the `preprocess` step there with `--run_pca true` to obtain the tensor, the PC table and the sex map, then create the stratified null from the tensor:

```bash
sieve-create-null-baseline \
  --input preprocessed.pt \
  --output preprocessed_NULL.pt \
  --stratify-pc-map pc_map.tsv \
  --stratify-num-pcs 10 \
  --n-strata 10
```

Copy only `preprocessed.pt`, `preprocessed_NULL.pt`, `pc_map.tsv` and `sample_sex.tsv` to remote storage, and start the remote run from them:

```bash
nextflow run lescailab/sieve-nextflow \
  -profile docker,gpu \
  --preprocessed_data <BUCKET>/preprocessed.pt \
  --null_data <BUCKET>/preprocessed_NULL.pt \
  --pc_map <BUCKET>/pc_map.tsv \
  --num_pcs 10 \
  --run_pca false \
  --sex_map <BUCKET>/sample_sex.tsv \
  --outdir <BUCKET>/results
```

### Cohort run on Google Batch from tensors

One run per cohort trains the main level with cross-validation, explains the selected model, trains and compares the null, and repeats training, explanation and null comparison at the other levels on the selected fold's partition. At the main level, the ablation uses the selected fold and its null. The inputs are the converted tensor, the sex map and the PC table; no VCF or phenotype file is needed.

Google Cloud settings go in a separate configuration file:

```groovy
// gcp.config
google.project  = '<PROJECT_ID>'
google.location = '<REGION>'
```

Parameters for one cohort:

```yaml
# cohort_a.yaml
cohort_id: cohort_a
genome_build: GRCh37
execute_step: cv,explain,null,ablation
default_train_level: L3
cv_folds: 5
preprocessed_data: gs://<BUCKET>/data/cohort_a/preprocessed.pt
sex_map: gs://<BUCKET>/data/cohort_a/sample_sex.tsv
pc_map: gs://<BUCKET>/data/cohort_a/pc_map.tsv
run_pca: false
num_pcs: 10
null_n_strata: 10
train_seed: 42
null_seed: 101
train_lr: 0.00001
train_lambda_attr: 0.1
train_latent_dim: 32
outdir: gs://<BUCKET>/results/cohort_a
```

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile google_batch_a100_no_fusion,docker,gpu \
  -c gcp.config \
  -params-file cohort_a.yaml \
  -work-dir gs://<BUCKET>/work/cohort_a
```

- `train_seed` seeds every training; `null_seed` seeds the label permutation of the null. They are independent.
- The null is created in the run, permuted within PC strata. A null made beforehand can be given with `null_data` instead; it is then checked against the tensor and the PC design, and `null_seed` and `null_n_strata` do not apply.
- Fixed `train_lr`, `train_lambda_attr` and `train_latent_dim` skip the grid search. Without them the run performs the grid search first.
- The selected fold's partition reaches the null and ablation models only when cross-validation runs in the same invocation. With `best_checkpoint`, with `cv_folds 1`, or with `execute_step` set to `ablation` alone, they use random splits set by `val_split`.

## Training hyperparameters

The hyperparameters come from one of three sources:

1. a file given with `--best_params`, such as the `config.yaml` written by `sieve-train`; the grid search is skipped;
2. `--train_lr`, `--train_lambda_attr` and `--train_latent_dim` together; the grid search is skipped;
3. otherwise the grid search, followed by selection of the best run.

A `--train_*` value given at launch overrides the file, and the file overrides the built-in defaults listed in the parameter tables. Run-specific keys in the file (paths, `cv`, `level`, `experiment_name`, `output_dir`) are ignored. PC settings come only from the pipeline parameters: `pc_map` and `num_pcs` in the file are not used.

With cross-validation, the null model trains on the same individuals and the same train and validation partition as the selected fold, with permuted labels (`--null_use_best_fold_split true`). Cross-validation reseeds with `--train_seed` before each fold, so the null model starts from the same random state as the selected fold. On CPU, a single training on a fold's partition reproduces that fold exactly. Without cross-validation the null uses a random split set by `--val_split`.

The ablation models, real and null at every level, train on the same partition (`--ablation_use_best_fold_split true`). At `--default_train_level` the ablation uses the selected fold and the main null model instead of training them again, provided the main null also trains on the fold's partition (`--null_use_best_fold_split true`). Each ablation model is a separate training seeded with `--train_seed`, so at every level the real and null models differ only in their labels. This needs cross-validation in the same run, with `--cv_folds` above 1 and no `--best_checkpoint`; otherwise, or with `--ablation_use_best_fold_split false`, each ablation model uses a stratified random split set by `--val_split`. Grid-search trainings use their own split.

## Step selection

By default, `--execute_step` is unset and the pipeline requests all defined steps:

```text
sex, preprocess, grid, cv, explain, ablation, null, epistasis, validation, plots
```

Limit execution with a comma-separated list:

```bash
--execute_step explain,null,validation
```

Allowed step names are:

- `sex`
- `preprocess`
- `grid`
- `cv`
- `explain`
- `ablation`
- `null`
- `epistasis`
- `validation`
- `plots`

Later steps still need their upstream data channels. If you omit upstream steps, provide the corresponding shortcut artefacts where the pipeline exposes them. See [workflow steps](../guidelines/workflow-steps.md) for the dependency map.

**`ablation` note:** selecting `ablation` automatically triggers null-baseline dataset creation (`SIEVE_CREATE_NULL_BASELINE`) so that per-level null comparisons always run. Adding `null` to the step list additionally runs the full L3 null training and attribution comparison.

## Profiles

Common profiles defined in `nextflow.config`:

| Profile | Purpose |
| --- | --- |
| `test` | Bundled minimal test data from `conf/test.config`. |
| `test_full` | Includes `conf/test_full.config`, currently mirroring `test`. |
| `docker` | Run processes in Docker containers. |
| `singularity` / `apptainer` | Run processes with Singularity or Apptainer. |
| `conda` / `mamba` | Build module Conda environments. |
| `gpu` | Adds GPU runtime options and process accelerators for GPU-capable profiles, and sets `--num_workers 2`. |
| `wave` | Enables Wave with frozen conda/container strategy. |
| `google_batch_a100_no_fusion` | Google Batch executor with A100 GPU machines; standard GCS file staging (Fusion disabled). Combine with `docker,gpu`. |
| `debug` | Enables additional process-name validation and debug settings. |

Combine profiles with commas:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile docker,gpu \
  --vcf /path/to/data.vcf.gz \
  --phenotypes /path/to/phenotypes.tsv \
  --genome_build GRCh37 \
  --outdir results
```

## Advanced parameters

Training defaults are configured in `nextflow.config` and exposed in `nextflow_schema.json`. The most commonly adjusted values are:

| Parameter | Default |
| --- | --- |
| `--cohort_id` | `cohort` |
| `--default_train_level` | `L3` |
| `--cv_folds` | `5` |
| `--val_split` | `0.2` |
| `--train_device` | `cuda` |
| `--train_epochs` | `100` |
| `--train_batch_size` | `16` |
| `--train_chunk_size` | `3000` |
| `--null_seed` | `42` |
| `--null_bootstrap` | `1000` |
| `--num_workers` | `0`; `2` with the `gpu` profile |

`--num_workers` sets the DataLoader worker processes of every training step. The workers build the batches while the GPU trains, and the order of the batches does not depend on the number of workers. On CPU the trained weights are then the same with any number of workers; on CUDA, the floating-point accumulation in the chunk aggregation is not guaranteed to be deterministic, so the weights can differ slightly between runs. Each worker is a fork of the training process and holds the dataset in memory, so the memory available to a training task must cover one copy per worker in addition to the main process.

The internal grid-search parameters are:

- `--grid_lr`
- `--grid_lambda_attr`
- `--grid_latent_dim`
- `--grid_hidden_dim`
- `--grid_num_attention_layers`

### Additional training parameters

Types, defaults and base descriptions in this table come from `nextflow_schema.json`.

| Parameter | Type | Default | Description |
| --- | --- | --- | --- |
| `--train_aggregation_method` | string | `mean` | Aggregation method passed to SIEVE training. |
| `--train_chunk_overlap` | integer | `0` | Overlap between adjacent chunks (forwarded to `sieve-train --chunk-overlap`). |
| `--train_class_weighting` | string | `auto` | Inverse-frequency class weighting strategy (forwarded to `sieve-train --class-weighting`). |
| `--train_classifier_type` | string or null | Not set | Optional classifier-head architecture (forwarded to `sieve-train --classifier-type`). When null, the SIEVE default is used. |
| `--train_early_stopping` | integer | `10` | Early stopping patience for training runs. |
| `--train_gradient_accumulation_steps` | integer | `4` | Gradient accumulation steps for all training stages. |
| `--train_gradient_clip` | number | `1.0` | Gradient clipping threshold for all training stages. |
| `--train_hidden_dim` | integer | `64` | Default hidden dimension used across training stages. |
| `--train_num_attention_layers` | integer | `1` | Default number of attention layers used across training stages. |
| `--train_num_heads` | integer or null | Not set | Optional fixed number of attention heads (forwarded to `sieve-train --num-heads`). |

The `flatten` classifier head is the SIEVE default and the head used throughout this pipeline. `attention_pool` is available as an alternative and underperformed on the cohorts tested; use the framework [command reference for `sieve-train`](https://lescailab.github.io/sieve-project/command-reference/#trainpy) for its CLI contract.

### Explainability parameters

| Parameter | Type | Default | Description |
| --- | --- | --- | --- |
| `--explain_aggregation_method` | string or null | Not set | Score aggregation method used by `sieve-explain` (`--aggregation-method`). |
| `--explain_attention_percentile` | number or null | Not set | Percentile cutoff when `--explain_attention_threshold_mode` is `percentile` (`--attention-percentile`). |
| `--explain_attention_threshold` | number or null | Not set | Minimum attention weight to keep an interaction (`--attention-threshold`). |
| `--explain_attention_threshold_mode` | string or null | Not set | Attention threshold mode (`--attention-threshold-mode`). |
| `--explain_batch_size` | integer or null | Not set | Dataloader batch size for `sieve-explain` (`--batch-size`). |
| `--explain_max_variants` | integer or null | Not set | Maximum variants per sample considered during integrated-gradients computation (`--max-variants`). |
| `--explain_n_steps` | integer or null | Not set | Integration steps for integrated-gradients in `sieve-explain` (`--n-steps`). |
| `--explain_skip_attention` | boolean | `false` | Skip attention analysis in `sieve-explain` (`--skip-attention`). |
| `--explain_skip_ig` | boolean | `false` | Skip integrated-gradients computation in `sieve-explain` (`--skip-ig`). |
| `--explain_top_k_interactions` | integer or null | Not set | Number of top interactions extracted by `sieve-explain` (`--top-k-interactions`). |
| `--explain_top_k_variants` | integer or null | Not set | Number of top variants extracted by `sieve-explain` (`--top-k-variants`). |

See the framework [command reference for `sieve-explain`](https://lescailab.github.io/sieve-project/command-reference/#explainpy) for the scientific and CLI context behind these controls.

### Covariate and chromosome parameters

| Parameter | Type | Default | Description |
| --- | --- | --- | --- |
| `--run_pca` | boolean | `true` | Compute PCs from `--vcf` with PLINK2; makes the run PC-adjusted. |
| `--pc_map` | string or null | Not set | PC table already computed (`sample_id`, `PC1`, `PC2`, ...), used with `--run_pca false`; makes the run PC-adjusted. |
| `--num_pcs` | integer | `10` | PCs used as covariates and for the null strata in a PC-adjusted run. |
| `--pca_n_pcs` | integer | `20` | PCs computed by PLINK2. |
| `--pca_maf`, `--pca_geno`, `--pca_mind`, `--pca_r2` | number | `0.05`, `0.02`, `0.05`, `0.2` | PCA variant QC, sample QC and LD-pruning thresholds. |
| `--pca_exclude_failed_samples` | boolean | `false` | Leave out of the analysis the samples removed by PCA sample QC (`--pca_mind`); by default the run stops and lists them. |
| `--pca_lrld_file` | string or null | Not set | Long-range LD regions for builds other than GRCh37. |
| `--null_data` | string or null | Not set | Null tensor to use instead of creating one; checked against the real tensor and the design. |
| `--null_n_strata` | integer | `10` | PC-propensity strata of the null permutation. |
| `--chrx_include_sex_chroms` | boolean | `false` | Include sex chromosomes in the corrected output of `sieve-correct-chrx-bias` (`--include-sex-chroms`). |
| `--compare_exclude_sex_chroms` | boolean | `false` | Drop sex-chromosome variants in `sieve-compare-attributions` (`--exclude-sex-chroms`). |

The PC table reaches every training, explanation and null-creation step. The framework [command reference](https://lescailab.github.io/sieve-project/command-reference/) describes how the covariates enter the model.

Optional validation resources:

- `--clinvar_tsv`
- `--gwas_tsv`
- `--go_mapping_json`

If none of the validation resources are supplied and `validation` is selected, the workflow runs the reference-download module to fetch all three. If any subset is supplied, the missing resources are omitted rather than downloaded; partial downloads are not triggered.

Generic nf-core-derived options such as `--email`, `--help`, `--version`, `--monochrome_logs` and the `--config_profile_*` family behave as in other nf-core-derived pipelines and are listed in `nextflow_schema.json`.

## Parameter files

Use a YAML or JSON parameter file for repeatable runs:

```bash
nextflow run lescailab/sieve-nextflow \
  -r 1.4.2 \
  -profile docker,gpu \
  -params-file params.yml
```

Keep dataset-specific paths in local parameter files or execution commands, not in committed documentation.
