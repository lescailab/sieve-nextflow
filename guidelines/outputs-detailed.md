# Detailed Outputs

All paths are relative to `--outdir`. The cohort directory is `--cohort_id`, defaulting to `cohort`.

!!! info "Scientific interpretation"

    This page identifies published files and their pipeline locations. Use the framework's [Interpreting Results](https://lescailab.github.io/sieve-project/interpreting-results/) guide for scientific interpretation.

## High-level tree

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
│   ├── epistasis/
│   └── validation/
└── pipeline_info/
```

`<level>` is an annotation level, L0 to L3. The main analysis is published as level `--default_train_level` (L3 by default): its real model is the best cross-validation fold, or the single training when `--cv_folds 1`, and its null model is the headline null.

## Data

```text
<cohort_id>/data/sample_sex.tsv
<cohort_id>/data/preprocessed.pt
<cohort_id>/data/<cohort_id>_pc_map.tsv
<cohort_id>/data/pca/
<cohort_id>/data/null_dataset/
```

`sample_sex.tsv` is the effective sex map. It may be inferred or copied from `--sex_map`.

`preprocessed.pt` is the SIEVE-ready tensor dataset generated from raw inputs. A tensor supplied with `--preprocessed_data` is an input and is not copied to the results.

The PC table and `pca/` (PLINK2 eigenvalues and eigenvectors) are published when the PC-adjusted design computes them. `null_dataset/` holds the null tensor `preprocessed_NULL.pt` and its creation log, or the design check of a null supplied with `--null_data`.

## Models, comparisons and gene lists per level

```text
<cohort_id>/ablation/<level>/
├── calibrated_rankings.csv
├── bootstrap_gene_stats.csv
├── bootstrap_summary.yaml
├── real/
├── null/
├── comparison/
│   ├── comparison_summary.yaml
│   ├── comparison_output/
│   └── corrected/
└── gene_lists/
    ├── gene_list_by_delta_rank.tsv
    ├── gene_list_by_z_attribution.tsv
    └── variant_significance_rankings.csv
```

`real/` and `null/` hold `config.yaml` and `best_model.pt`, with `results.yaml` for a single training. At the main level after cross-validation, `real/` holds the selected fold's model and configuration, its `fold_info.yaml` (the partition) and `cv_folds_summary.tsv`.

`calibrated_rankings.csv`, `bootstrap_gene_stats.csv` and `bootstrap_summary.yaml` come from the same bootstrap calibration task, which compares the real attributions with bootstrap resamples of the null attributions.

Important files:

| File | Meaning |
| --- | --- |
| `calibrated_rankings.csv` | Bootstrap-calibrated variant ranking, with the real-against-null significance columns. |
| `bootstrap_gene_stats.csv` | Gene-level statistics of the bootstrap calibration. |
| `bootstrap_summary.yaml` | Top-k overlap and Kolmogorov-Smirnov summary of the bootstrap calibration. |
| `comparison/comparison_summary.yaml` | Summary emitted by real-vs-null attribution comparison. |
| `comparison/comparison_output/variant_rankings_with_significance.csv` | Variant ranking table with significance fields when produced. |
| `comparison/comparison_output/significant_variants.csv` | Significant variant subset when produced. |
| `comparison/corrected/corrected_variant_rankings.csv` | Variant rankings after chrX-bias correction. |
| `comparison/corrected/corrected_gene_rankings.csv` | Gene-level corrected rankings. |
| `comparison/corrected/correction_report.yaml` | Correction summary. |

## Discovery

`<cohort_id>/ablation/<default_train_level>/gene_lists/gene_list_by_delta_rank.tsv` (`ablation/L3/gene_lists/` with the default level) is the primary discovery result. Delta-rank is derived from bootstrap-resampled null attributions by `SIEVE_BOOTSTRAP_NULL_CALIBRATION`; it is scale-free and stable across annotation levels.

`gene_list_by_z_attribution.tsv` is a secondary diagnostic. Its z-score is computed per chromosome, which flattens genome-wide signal, and it is retained for Manhattan-plot visualisation and continuity with earlier runs.

`variant_significance_rankings.csv` in the same folder is its variant-level counterpart.

| Parameter | Default | Role |
| --- | --- | --- |
| `--bootstrap_top_k` | `50,100,200,500,1000` | Comma-separated top-k thresholds for delta-rank overlap summaries. |
| `--bootstrap_gene_delta_rank_aggregation` | `max` | Aggregates per-variant delta-rank to gene level with `max` or `mean`. |
| `--bootstrap_exclude_sex_chroms` | `false` | Drops sex-chromosome variants before bootstrap calibration when enabled. |
| `--bootstrap_min_variants_per_gene` | `10` | Minimum variants required to compute gene-level statistics. |

## Training histories

```text
<cohort_id>/training_histories/<level>/real/
<cohort_id>/training_histories/<level>/null/
<cohort_id>/training_histories/<level>/real_cv/
```

`real/` and `null/` hold `training_history.yaml` with `results.yaml`; at the main level after cross-validation, `real/` holds the selected fold's history and `fold_info.yaml`. `real_cv/` holds every cross-validation fold (`fold_<i>/` with `training_history.yaml`, `fold_info.yaml`, `config.yaml` and the fold's checkpoints), `cv_results.yaml` and the run folder `cv_run/`.

## Raw attributions

```text
<cohort_id>/raw_attributions/<level>/real/
<cohort_id>/raw_attributions/<level>/null/
```

Each folder is the explainability output of one model. Key files:

```text
sieve_variant_rankings.csv
sieve_gene_rankings.csv
sieve_interactions.csv
attributions.npz
analysis_metadata.yaml
```

## CO2 consumption

```text
<cohort_id>/co2_consumption/<level>/real/
<cohort_id>/co2_consumption/<level>/null/
<cohort_id>/co2_consumption/grid_search/
```

CodeCarbon measurements: `emissions.csv` of the training (the whole cross-validation for the main real model) and `explain_emissions.csv` of the explanation; one file per grid run in `grid_search/`.

## Ablation comparison across levels

```text
<cohort_id>/ablation/comparison_levels/
<cohort_id>/ablation/comparison_levels/delta_rank/
<cohort_id>/ablation/comparison_levels/z_attribution/
```

Key files:

```text
ablation_summary.tsv
ablation_summary.yaml
ablation_jaccard_matrix.tsv
level_specific_variants.tsv
ablation_comparison_plot.png
```

`ablation_summary.tsv` lists the validation AUC, accuracy and loss of the real model at each level. When the ablation takes `--default_train_level` from the main analysis, that row is the best cross-validation fold at its best epoch, and the other levels are single trainings on that fold's partition. When the ablation trains that level itself (see [Annotation levels in the ablation](https://github.com/lescailab/sieve-nextflow/blob/dev/docs/output.md#annotation-levels-in-the-ablation)), its outputs at that level are published as level `retrained_<level>`, in `ablation/retrained_<level>/` and the matching folders of `training_histories/`, `raw_attributions/` and `co2_consumption/`. `delta_rank/` compares the bootstrap-calibrated rankings of the levels by delta rank, the primary comparison; `z_attribution/` compares the chrX-corrected rankings by z-attribution, for visualisation. Each holds `ablation_jaccard_matrix.tsv`, `level_specific_variants.tsv` and `ablation_comparison_plot.png`.

## Epistasis

```text
<cohort_id>/epistasis/L3/epistasis_audit/
<cohort_id>/epistasis/L3/gene_interactions/
```

Key files:

```text
epistasis_validation.csv
gene_pair_interactions.csv
gene_interaction_network_edges.csv
gene_interaction_network_nodes.csv
gene_interaction_summary.yaml
```

`epistasis_validation.csv` is emitted only when the real explainability interaction file contains non-empty interaction rows.

## Validation and plots

```text
<cohort_id>/validation/validation_report.yaml
<cohort_id>/validation/validation_output/
<cohort_id>/validation/plots/
<cohort_id>/validation/plots_manifest.tsv
```

Validation can use supplied reference resources or downloaded references. Plot collection depends on plot-source directories produced by selected upstream steps.

`SIEVE_COLLECT_PLOTS` searches those source directories for PNG, JPEG, SVG, PDF, EPS and TIFF files. It publishes them under `<cohort_id>/validation/plots/` with sequential filename prefixes and writes the source-to-destination mapping to `<cohort_id>/validation/plots_manifest.tsv`. When no supported plot files are available, it writes `<cohort_id>/validation/plots/0000__no_plots_found.txt`.

## Pipeline info

```text
pipeline_info/execution_timeline_<timestamp>.html
pipeline_info/execution_report_<timestamp>.html
pipeline_info/execution_trace_<timestamp>.txt
pipeline_info/pipeline_dag_<timestamp>.html
pipeline_info/params_<timestamp>.json
pipeline_info/nf_core_sieve_software_versions.yml
pipeline_info/manifest.tsv
```

`manifest.tsv` lists every file published under `<cohort_id>/`, one row per file, with its cohort, level, model, path, producing process, task hash, size and CRC32C checksum.

Use these files to audit command parameters, runtime behaviour, task failures, and software versions.
