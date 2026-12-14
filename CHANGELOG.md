# lescailab/sieve: Changelog

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## v1.4.3 - 2026-12-14

### `Changed`

- Requires Nextflow 25.10.0 or later, and runs on the latest Nextflow release (26.10).
- Results are published per annotation level: `ablation/<level>/`, `training_histories/<level>/`, `raw_attributions/<level>/` and `co2_consumption/<level>/`, with the main analysis as level `default_train_level`. The folders `real_experiments/`, `null_baselines/`, `attribution_comparison/`, `discovery/` and `co2/` are no longer written.

### `Added`

- The bootstrap gene statistics and summary (`bootstrap_gene_stats.csv`, `bootstrap_summary.yaml`) are published for every level, as are the training history of every model and of every cross-validation fold.
- `pipeline_info/manifest.tsv` lists each published file with its producing process, task hash, size and CRC32C checksum.

## v1.4.2 - 2026-12-12

### `Changed`

- SIEVE 1.4.2 container: cross-validation reseeds before each fold. On CPU, a single training on a fold's split reproduces that fold exactly.
- At `default_train_level` the ablation uses the main analysis (best cross-validation fold, its null model, comparison and bootstrap) instead of training the level again.
- The cross-level ranking comparison uses delta rank on the bootstrap-calibrated rankings, published in `ablation/comparison_levels/delta_rank/`; the z-attribution comparison moves to `ablation/comparison_levels/z_attribution/`.
- Bootstrap calibration reads the real-against-null comparison output, so the calibrated rankings carry its significance columns.

### `Added`

- `--num_workers`: DataLoader workers for every training step; the `gpu` profile sets 2.

### `Fixed`

- Every published path belongs to one task: main and ablation outputs no longer overwrite each other at the main level, an ablation that trains the main level itself publishes it under `ablation/retrained_<level>/`, and the variant significance rankings are published per level.

## v1.4.1 - 2026-12-06

### `Changed`

- SIEVE 1.4.1 container: faster training on GPU, reducing cloud cost, with training reproducible on a given GPU.
- The pipeline version follows the SIEVE framework version from this release.

## v1.0.1 - 2026-12-04

### `Fixed`

- Ablation models, real and null, train on the selected cross-validation fold's partition (`ablation_use_best_fold_split`, default true), so that all levels and their nulls share the same individuals in training and validation.
- The Gene Ontology download sends a User-Agent header; the annotation server refused the request without it (HTTP 403).

## v1.0.0 - 2026-12-03

### `Added`

- SIEVE 1.4.0 container.
- Population-structure design: `--run_pca` computes ancestry PCs from the VCF with PLINK2 (exome protocol), or `--pc_map` supplies a PC table; `--num_pcs` sets the number of PCs used by training, explanation and the null.
- Stratified null: labels are permuted within strata of PC-based case propensity (`--null_n_strata`); a null tensor made elsewhere is given with `--null_data` and checked against the PC design.
- Null training on the partition of the best cross-validation fold (`--null_use_best_fold_split`).
- `--chromosome_embedding` option for the chromosome embedding of the model.
- `RESOLVE_TRAINING_PARAMS` subworkflow: training parameters come from the grid search, a parameter file (`--best_params`) or `--train_*` values; values given at launch take precedence over file values.
- Publication of training histories, fold metadata, null creation logs and CodeCarbon emissions files.
- Runs starting from tensors without a VCF (`--preprocessed_data`, `--sex_map`, `--pc_map`).

### `Changed`

- `--chrx_include_sex_chroms` defaults to `true`.
- The sex map is passed to the explanation step.

## v1.1.0dev - 2026-05-25

Sync with upstream `sieve-project` v1.2.0 → v1.3.0 and add execution shortcuts.

### `Added`

- **Fixed-parameter shortcut for skipping the hyperparameter grid.**
  When `--train_lr`, `--train_lambda_attr`, and `--train_latent_dim` are all
  provided, the Cartesian grid is bypassed; the new `SIEVE_EMIT_BEST_PARAMS`
  module materialises the in-memory params map as `best_params.yaml` so the
  same downstream channels flow without further changes.
- **Single-training mode via `--cv_folds 0|1`.** When cross-validation is not
  required, the main model is trained once with `SIEVE_TRAIN_SINGLE`
  (`--val-split` used for the train/validation split), skipping
  `SIEVE_TRAIN_CV` and `SIEVE_SELECT_BEST_CHECKPOINT`.
- **Delta-rank from bootstrap calibration is now the primary top-k selector
  in the main branch.** `SIEVE_GENERATE_GENE_LIST` runs at the end of
  `TRAIN_AND_EXPLAIN` (not only inside `ABLATION`) and emits
  `gene_list_by_delta_rank.tsv`, `gene_list_by_z_attribution.tsv` (secondary
  diagnostic), and `variant_significance_rankings.csv` under
  `<cohort>/discovery/`.
- Surface-area sync with upstream `sieve-project` 1.2.0 → 1.3.0:
  - `--train_classifier_type` (`flatten` | `attention_pool`) (new in 1.3.0)
  - `--train_num_heads`, `--train_chunk_overlap`, `--train_class_weighting`
  - `--pc_map`, `--num_pcs` (population-structure covariates)
  - `--explain_n_steps`, `--explain_max_variants`, `--explain_top_k_variants`,
    `--explain_top_k_interactions`, `--explain_attention_threshold`,
    `--explain_attention_threshold_mode`, `--explain_attention_percentile`,
    `--explain_aggregation_method`, `--explain_skip_ig`,
    `--explain_skip_attention`, `--explain_batch_size`
  - `--bootstrap_top_k`, `--bootstrap_gene_delta_rank_aggregation`,
    `--bootstrap_exclude_sex_chroms`, `--bootstrap_min_variants_per_gene`
    (plus `bootstrap_summary.yaml` and `bootstrap_gene_stats.csv` outputs)
  - `--compare_exclude_sex_chroms`, `--chrx_include_sex_chroms`

### `Changed`

- `validateSieveArguments` now also validates `--cv_folds`, the all-or-none
  rule for fixed training hyperparameters, the `--train_classifier_type`
  enum, and warns about the source-of-best-params precedence
  (`--best_checkpoint` > `--best_params` > fixed `--train_*`).
- `nextflow_schema.json` lowered `cv_folds` minimum from 2 to 0 to allow
  single-training mode.

### `Fixed`

- **Module conda env pins bumped from `lescailab::sieve==1.0.0` to
  `lescailab::sieve==1.3.0`** across all 17 sieve-CLI modules, aligning
  the conda profile with the container profile.
- **Hard-coded `('sieve','1.0.0')` versions tuples replaced with
  `path "versions.yml", emit: versions, topic: 'versions'`** in all 13
  modules that previously emitted a stale literal (plus `emit_sex_map`,
  `emit_best_params`, `collect_plots`); pipeline software provenance is
  now driven by each module's runtime `versions.yml`.
- **All `meta.yml` tool-version blocks updated to `1.3.0`** (was a mix
  of `1.0.0` and `1.2.0`).
- `SIEVE_EMIT_BEST_PARAMS` now passes the in-memory params map to Python
  via a side `params.json` file instead of single-quote-interpolating it
  into the heredoc, removing the injection / breakage risk around
  values containing quotes, backslashes, or newlines.
- `validate_discoveries/meta.yml` now declares the optional reference
  inputs as `type: file` to match the actual `path()` channels.
- `subworkflows/nf-core/utils_nfschema_plugin/tests/nextflow.config`
  realigned to `nf-schema@2.5.1` to match the pipeline pin.
- `guidelines/installation.md` corrected the `mkdocs serve` command —
  `mkdocs.yml` lives at the repository root, not under `guidelines/`.
- `SIEVE_COLLECT_PLOTS` now declares `plot_sources` as `path` (with
  `stageAs: '?/*'`) instead of `val`, so plot directories from remote
  / distributed executors are correctly staged into the task work dir.
- `SIEVE_GENERATE_GENE_LIST` no longer takes the unused
  `variant_rankings_with_significance` input; the chrX-corrected
  variant rankings remain the source of `variant_significance_rankings.csv`.
  Call sites in `TRAIN_AND_EXPLAIN` and `ABLATION` adjusted accordingly.
- Dropped the `-C` (noclobber) bash flag from `process.shell` in both
  `nextflow.config` and `tests/component_process.config`; it was blocking
  legitimate `> versions.yml` rewrites on retries and idempotent scripts.
- Regenerated `tests/component_select_best_params.nf.test.snap` and
  `tests/component_select_best_checkpoint.nf.test.snap` to match the
  new path-based `versions` output.

## v1.0.0dev - 2026-03-05

Initial release of lescailab/sieve, created with the [nf-core](https://nf-co.re/) template.

### `Added`

- Complete SIEVE workflow implementation for case-control variant discovery
  - Sex inference module for chromosome-based sex determination
  - VCF preprocessing with annotation level encoding (L0-L3)
  - Hyperparameter grid search with parallel training
  - Cross-validation training with best parameter selection
  - Best checkpoint selection based on AUC/accuracy/loss metrics
  - Model explainability with variant attribution analysis
  - Ablation experiments across annotation levels (L0, L1, L2, L3)
  - **Ablation ranking comparison** with Jaccard similarity analysis and level-specific variant identification
  - Null baseline comparison with permuted datasets
  - Conditional epistasis validation for interaction discovery
  - Discovery validation with optional external resources (ClinVar, GWAS, GO)
- Comprehensive plot collection and aggregation across all workflow stages
- Support for resumable workflows with artifact injection (`--preprocessed_data`, `--best_params`, `--best_checkpoint`)
- Selective step execution via `--execute_step` parameter
- Full test coverage with nf-test component tests
  - Component tests for ablation comparison, checkpoint selection, parameter selection
  - **Test for empty plot bundle handling** to ensure robustness on cloud storage

### `Fixed`

- **Handling of empty ablation plot bundles on cloud outputs** - ensures graceful fallback when no plot files are found
- Implicit closure parameter warnings for strict syntax compliance
  - Updated `ablation_compare`, `select_best_params`, and `collect_plots` modules
  - Fixed unused parameter warning in main workflow CLI argument parsing
- Suppressed nf-core specific linting checks for custom pipeline template
- Excluded test assets from pre-commit hooks and Prettier formatting
- Files unchanged warnings for custom pipeline templates

### `Dependencies`

- Nextflow >= 25.04.0 (strict syntax support)
- nf-schema plugin v2.5.1 for parameter validation
- SIEVE container: `ghcr.io/lescailab/sieve-container:f8e7db75b531e7d4`
- Python packages: pandas, numpy, scikit-learn, matplotlib, seaborn, pyyaml
- Support for Docker, Singularity, Apptainer, Conda, Podman

### `Deprecated`

N/A - Initial release
