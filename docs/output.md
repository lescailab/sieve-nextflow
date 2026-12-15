# lescailab/sieve: Output

This page describes published files produced by `main.nf` through the workflow `output` block. Paths are relative to `--outdir`; the cohort directory is controlled by `--cohort_id` and defaults to `cohort`.

Detailed interpretation guidance is in the [extended output guide](../guidelines/outputs-detailed.md).

## Directory layout

```text
<outdir>/
├── <cohort_id>/
│   ├── data/
│   ├── ablation/
│   │   ├── L0/ ... L3/
│   │   ├── retrained_<level>/
│   │   └── comparison_levels/
│   ├── training_histories/<level>/
│   ├── raw_attributions/<level>/
│   ├── co2_consumption/<level>/
│   ├── epistasis/L3/
│   └── validation/
└── pipeline_info/
```

`<level>` is an annotation level, L0 to L3. The main analysis is published as level `--default_train_level` (L3 by default): its real model is the best cross-validation fold, or the single training when `--cv_folds 1`, and its null model is the headline null. The exact contents depend on `--execute_step` and shortcut artefacts.

## Key outputs

| Path | Contents |
| --- | --- |
| `<cohort_id>/data/sample_sex.tsv` | Effective sex map used downstream, either inferred or copied from `--sex_map`. |
| `<cohort_id>/data/preprocessed.pt` | Encoded SIEVE dataset used for training and explainability. |
| `<cohort_id>/data/<cohort_id>_pc_map.tsv`, `data/pca/` | PC table and PLINK2 eigenvalues and eigenvectors, when the PC-adjusted design computes them. |
| `<cohort_id>/data/null_dataset/` | Null tensor `preprocessed_NULL.pt` and its creation log, or the design check of a null supplied with `--null_data`. |
| `<cohort_id>/ablation/<level>/calibrated_rankings.csv` | Bootstrap-calibrated variant ranking, real against null. |
| `<cohort_id>/ablation/<level>/bootstrap_gene_stats.csv` | Gene-level statistics from the same bootstrap task. |
| `<cohort_id>/ablation/<level>/bootstrap_summary.yaml` | Top-k overlap and Kolmogorov-Smirnov summary from the same bootstrap task. |
| `<cohort_id>/ablation/<level>/real/` | `config.yaml` and `best_model.pt` of the real model, with `results.yaml` for a single training. At the main level after cross-validation: the selected fold's model and configuration, its `fold_info.yaml` and `cv_folds_summary.tsv`. |
| `<cohort_id>/ablation/<level>/null/` | `results.yaml`, `config.yaml` and `best_model.pt` of the null model. |
| `<cohort_id>/ablation/<level>/comparison/` | Raw real-against-null comparison (`comparison_summary.yaml`, `comparison_output/`) and chrX-corrected rankings (`corrected/`). |
| `<cohort_id>/ablation/<level>/gene_lists/` | `gene_list_by_delta_rank.tsv`, `gene_list_by_z_attribution.tsv` and `variant_significance_rankings.csv`. |
| `<cohort_id>/ablation/comparison_levels/ablation_summary.{tsv,yaml}` | Validation AUC, accuracy and loss of the real model at each annotation level. |
| `<cohort_id>/ablation/comparison_levels/delta_rank/` | Cross-level comparison of the bootstrap-calibrated rankings by delta rank, the primary comparison: Jaccard overlap of the top-ranked variants, level-specific variants and plot. |
| `<cohort_id>/ablation/comparison_levels/z_attribution/` | The same comparison of the chrX-corrected rankings by z-attribution, for visualisation. |
| `<cohort_id>/training_histories/<level>/real/` | `training_history.yaml` of the real model, with `results.yaml`, or `fold_info.yaml` of the selected fold at the main level. |
| `<cohort_id>/training_histories/<level>/null/` | `training_history.yaml` and `results.yaml` of the null model. |
| `<cohort_id>/training_histories/<level>/real_cv/` | Every cross-validation fold (`fold_<i>/` with `training_history.yaml`, `fold_info.yaml`, `config.yaml` and the fold's checkpoints), `cv_results.yaml` and the run folder `cv_run/`. |
| `<cohort_id>/raw_attributions/<level>/{real,null}/` | Explainability output: variant and gene rankings, interactions, `attributions.npz`, per-sample attributions and `analysis_metadata.yaml`. |
| `<cohort_id>/co2_consumption/<level>/{real,null}/` | CodeCarbon `emissions.csv` of the training (the whole cross-validation for the main real model) and `explain_emissions.csv` of the explanation. |
| `<cohort_id>/co2_consumption/grid_search/` | CodeCarbon emissions of each hyperparameter grid run. |
| `<cohort_id>/epistasis/L3/epistasis_audit/` | Epistasis validation output when interactions are available. |
| `<cohort_id>/epistasis/L3/gene_interactions/` | Gene interaction tables and network edge and node tables. |
| `<cohort_id>/validation/` | Discovery validation report and collected plots when selected. |
| `pipeline_info/manifest.tsv` | One row per published file under `<cohort_id>/` (see below). |
| `pipeline_info/` | Nextflow trace, timeline, report, DAG, parameter snapshot, and software versions. |

## Published-file manifest

`pipeline_info/manifest.tsv` lists every file published under `<cohort_id>/`, one row per file, with the columns:

| Column | Contents |
| --- | --- |
| `cohort` | `--cohort_id`. |
| `level` | Annotation level (L0 to L3, `retrained_<level>`), or `-` for outputs that belong to no level. |
| `model` | `real`, `null`, or `-` for outputs that compare the two or belong to neither. |
| `path` | Path relative to `--outdir`. |
| `process` | Fully qualified name of the process that wrote the file. |
| `task_hash` | Work directory of that task, as shown in the Nextflow log (for example `3c/4cde80...`). |
| `size` | Size in bytes. |
| `crc32c` | CRC32C checksum, eight hexadecimal digits. |

## Annotation levels in the ablation

The main analysis trains, explains and compares the model at `--default_train_level`, and publishes it under `ablation/<level>/` and the matching level folders of `training_histories/`, `raw_attributions/` and `co2_consumption/`, whether or not the ablation runs. When the main analysis and its null model run in the same invocation, the ablation takes this level from the main analysis: the best cross-validation fold (or the single training when `--cv_folds 1`), its null model, comparison and bootstrap calibration. The ablation trains the other levels on the same partition. This reuse requires the main real and null models to share the partition of the other levels: with cross-validation, `--ablation_use_best_fold_split` and `--null_use_best_fold_split` both true; with `--cv_folds 1`, the split from `--val_split`. Otherwise, and with a supplied `--best_checkpoint`, the ablation trains every level itself. When the main analysis also runs, the ablation's own outputs at `--default_train_level` are published as level `retrained_<level>`: `ablation/retrained_<level>/` with the internal layout of `ablation/<level>/`, and `retrained_<level>/` in `training_histories/`, `raw_attributions/` and `co2_consumption/`. A run with `--execute_step ablation` alone publishes every level in the usual folders.

## Notes

- `workflow.output.mode` follows `--publish_dir_mode`, which defaults to `copy`.
- `--execute_step` can suppress whole branches and their outputs.
- Files supplied with `--preprocessed_data`, `--pc_map`, `--null_data`, `--best_params` or `--best_checkpoint`/`--checkpoint_config` are inputs and are not copied to the results; outputs derived from them are published as usual.
- Epistasis validation is conditional on non-empty interaction rows from explainability output; other epistasis audit and aggregation steps may still run when `epistasis` is selected.
- When plot collection runs, `SIEVE_COLLECT_PLOTS` copies supported image files into `<cohort_id>/validation/plots/`, prefixes each copied filename with a sequence number and records its source in `<cohort_id>/validation/plots_manifest.tsv`. If no plots are available, the directory contains `<cohort_id>/validation/plots/0000__no_plots_found.txt`.

## Primary discovery selector

`<cohort_id>/ablation/<default_train_level>/gene_lists/gene_list_by_delta_rank.tsv` (`ablation/L3/gene_lists/` with the default level) is the primary discovery result. `SIEVE_BOOTSTRAP_NULL_CALIBRATION` derives delta-rank from bootstrap-resampled null attributions, providing a scale-free ranking that is stable across annotation levels. `gene_list_by_z_attribution.tsv` is a secondary diagnostic based on a per-chromosome z-score, which flattens genome-wide signal; the pipeline retains it for Manhattan-plot visualisation and continuity with earlier runs. `variant_significance_rankings.csv` in the same folder is its variant-level counterpart.

The selector is controlled by:

| Parameter | Default | Role |
| --- | --- | --- |
| `--bootstrap_top_k` | `50,100,200,500,1000` | Comma-separated top-k thresholds for delta-rank overlap summaries. |
| `--bootstrap_gene_delta_rank_aggregation` | `max` | Aggregates per-variant delta-rank to gene level with `max` or `mean`. |
| `--bootstrap_exclude_sex_chroms` | `false` | Drops sex-chromosome variants before bootstrap calibration when enabled. |
| `--bootstrap_min_variants_per_gene` | `10` | Minimum variants required to compute gene-level statistics. |
