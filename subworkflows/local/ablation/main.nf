//
// Subworkflow: Ablation analysis — train per-level models, explain, per-level null comparison,
//              generate gene lists, compare rankings, and plot comparison
//

include { SIEVE_TRAIN_SINGLE as SIEVE_TRAIN_SINGLE_ABLATION           } from '../../../modules/local/sieve/train_single/main'
include { SIEVE_TRAIN_SINGLE as SIEVE_TRAIN_SINGLE_NULL_ABLATION      } from '../../../modules/local/sieve/train_single/main'
include { SIEVE_EXPLAIN as SIEVE_EXPLAIN_ABLATION                     } from '../../../modules/local/sieve/explain/main'
include { SIEVE_EXPLAIN as SIEVE_EXPLAIN_NULL_ABLATION                } from '../../../modules/local/sieve/explain/main'
include { SIEVE_ABLATION_COMPARE                                       } from '../../../modules/local/sieve/ablation_compare/main'
include { SIEVE_ABLATION_RANKING_COMPARE as SIEVE_ABLATION_RANKING_COMPARE_DELTA } from '../../../modules/local/sieve/ablation_ranking_compare/main'
include { SIEVE_ABLATION_RANKING_COMPARE as SIEVE_ABLATION_RANKING_COMPARE_ZATTR } from '../../../modules/local/sieve/ablation_ranking_compare/main'
include { SIEVE_COMPARE_ATTRIBUTIONS as SIEVE_COMPARE_ATTRIBUTIONS_ABL } from '../../../modules/local/sieve/compare_attributions/main'
include { SIEVE_BOOTSTRAP_NULL_CALIBRATION as SIEVE_BOOTSTRAP_ABL      } from '../../../modules/local/sieve/bootstrap_null_calibration/main'
include { SIEVE_CORRECT_CHRX_BIAS as SIEVE_CORRECT_CHRX_BIAS_ABL       } from '../../../modules/local/sieve/correct_chrx_bias/main'
include { SIEVE_PLOT_ABLATION_COMPARISON as SIEVE_PLOT_ABLATION_COMPARISON_DELTA } from '../../../modules/local/sieve/plot_ablation_comparison/main'
include { SIEVE_PLOT_ABLATION_COMPARISON as SIEVE_PLOT_ABLATION_COMPARISON_ZATTR } from '../../../modules/local/sieve/plot_ablation_comparison/main'
include { SIEVE_GENERATE_GENE_LIST                                     } from '../../../modules/local/sieve/generate_gene_list/main'

include { effectiveNumPcs; checkComparisonLevels; trainingPublishItems } from '../../../lib/sieve_helpers'
workflow ABLATION {

    take:
    ch_selection_meta          // channel: val([id: cohort_id])
    ch_preprocessed_keyed      // channel: [ val(cohort_id), path(preprocessed) ]
    ch_sex_map_keyed           // channel: [ val(cohort_id), path(sex_map) ]
    ch_best_params_map_keyed   // channel: [ val(cohort_id), val(resolved training params) ]
    ch_null_preprocessed_keyed // channel: [ val(cohort_id), path(preprocessed_null) ]
    ch_pc_map_keyed            // channel: [ val(cohort_id), path(pc_map) or [] ]
    ch_split_keyed             // channel: [ val(cohort_id), path(best_fold_info.yaml) or [] ]
    reuse_main_level           // boolean: the main analysis covers default_train_level (model, null, comparison, bootstrap)
    ch_main_selection_payload  // channel: [ val(meta), path(selection payload dir) ] best CV fold or main single training
    ch_main_corrected          // channel: [ val(meta), path(corrected dir) ]
    ch_main_calibrated         // channel: [ val(meta), path(calibrated_rankings.csv) ]

    main:

    ch_versions = channel.empty()
    ch_plot_sources = channel.empty()

    def cohortMeta = [id: params.cohort_id ?: 'cohort']
    def numPcs = effectiveNumPcs(params)

    // A level the main analysis has already trained, explained and compared with its null
    // is taken from there: the best cross-validation fold, not a separate training.
    def mainLevel = reuse_main_level ? params.default_train_level : null
    def ablationLevels = ['L0', 'L1', 'L2', 'L3'].findAll { level -> level != mainLevel }
    def ch_main_payload     = reuse_main_level ? ch_main_selection_payload    : channel.empty()
    def ch_main_corr        = reuse_main_level ? ch_main_corrected            : channel.empty()
    def ch_main_calib       = reuse_main_level ? ch_main_calibrated           : channel.empty()

    ch_ablation_specs = channel
        .fromList(ablationLevels)
        .map { level ->
            tuple(
                cohortMeta.id,
                [id: cohortMeta.id, run_id: "ablation_${level}", stage: 'ablation', level: level],
                level,
                params.val_split
            )
        }

    // -----------------------------------------------------------------------
    // Real ablation training and explainability
    // -----------------------------------------------------------------------

    ch_ablation_train_input = ch_ablation_specs
        .combine(ch_preprocessed_keyed, by: 0)
        .combine(ch_sex_map_keyed, by: 0)
        .combine(ch_best_params_map_keyed, by: 0)
        .combine(ch_pc_map_keyed, by: 0)
        .combine(ch_split_keyed, by: 0)
        .map { _key, meta, level, val_split, preprocessed, sex_map, best_params_map, pc_map, split_file ->
            def ablationParams = new LinkedHashMap(best_params_map)
            ablationParams.put('annotation_level', level)
            tuple(meta, preprocessed, sex_map, ablationParams, level, val_split, split_file, pc_map)
        }

    SIEVE_TRAIN_SINGLE_ABLATION(ch_ablation_train_input)
    ch_versions = ch_versions.mix(SIEVE_TRAIN_SINGLE_ABLATION.out.versions)
    ch_plot_sources = ch_plot_sources.mix(SIEVE_TRAIN_SINGLE_ABLATION.out.selection_payload.map { _meta, run_dir -> run_dir })

    // Metrics comparison across levels
    ch_ablation_selection_dirs = SIEVE_TRAIN_SINGLE_ABLATION.out.selection_payload
        .mix(ch_main_payload)
        .toList()
        .map { items -> checkComparisonLevels(items, 'SIEVE_ABLATION_COMPARE') }
        .flatMap { items -> items.collect { _meta, run_dir -> run_dir } }
        .collect()

    SIEVE_ABLATION_COMPARE(
        ch_selection_meta,
        ch_ablation_selection_dirs
    )
    ch_versions = ch_versions.mix(SIEVE_ABLATION_COMPARE.out.versions)

    // Explain each ablation level
    ch_ablation_explain_input = SIEVE_TRAIN_SINGLE_ABLATION.out.train_artifacts
        .map { meta, _results, config, checkpoint ->
            tuple(meta, checkpoint, config)
        }
        .combine(ch_preprocessed_keyed.join(ch_pc_map_keyed, by: 0).join(ch_sex_map_keyed, by: 0).map { _cohort_id, preprocessed, pc_map, sex_map -> tuple(preprocessed, pc_map, sex_map) })
        .map { meta, checkpoint, config, preprocessed, pc_map, sex_map ->
            tuple(
                [id: meta.id, run_id: "explain_ablation_${meta.level}", stage: 'ablation', level: meta.level],
                checkpoint,
                config,
                preprocessed,
                false,
                pc_map,
                numPcs,
                sex_map
            )
        }

    SIEVE_EXPLAIN_ABLATION(ch_ablation_explain_input)
    ch_versions = ch_versions.mix(SIEVE_EXPLAIN_ABLATION.out.versions)

    // -----------------------------------------------------------------------
    // Per-level null training and explainability (reuse null preprocessed data)
    // -----------------------------------------------------------------------

    ch_null_ablation_train_input = ch_ablation_specs
        .combine(ch_null_preprocessed_keyed, by: 0)
        .combine(ch_sex_map_keyed, by: 0)
        .combine(ch_best_params_map_keyed, by: 0)
        .combine(ch_pc_map_keyed, by: 0)
        .combine(ch_split_keyed, by: 0)
        .map { _key, meta, level, val_split, preprocessed_null, sex_map, best_params_map, pc_map, split_file ->
            def nullParams = new LinkedHashMap(best_params_map)
            nullParams.put('annotation_level', level)
            tuple(
                [id: meta.id, run_id: "null_ablation_${level}", stage: 'ablation_null', level: level],
                preprocessed_null,
                sex_map,
                nullParams,
                level,
                val_split,
                split_file,
                pc_map
            )
        }

    SIEVE_TRAIN_SINGLE_NULL_ABLATION(ch_null_ablation_train_input)
    ch_versions = ch_versions.mix(SIEVE_TRAIN_SINGLE_NULL_ABLATION.out.versions)

    ch_null_ablation_explain_input = SIEVE_TRAIN_SINGLE_NULL_ABLATION.out.train_artifacts
        .map { meta, _results, config, checkpoint ->
            tuple(meta, checkpoint, config)
        }
        .combine(ch_null_preprocessed_keyed.join(ch_pc_map_keyed, by: 0).join(ch_sex_map_keyed, by: 0).map { _cohort_id, preprocessed_null, pc_map, sex_map -> tuple(preprocessed_null, pc_map, sex_map) })
        .map { meta, checkpoint, config, preprocessed_null, pc_map, sex_map ->
            tuple(
                [id: meta.id, run_id: "explain_null_ablation_${meta.level}", stage: 'ablation_null', level: meta.level],
                checkpoint,
                config,
                preprocessed_null,
                true,
                pc_map,
                numPcs,
                sex_map
            )
        }

    SIEVE_EXPLAIN_NULL_ABLATION(ch_null_ablation_explain_input)
    ch_versions = ch_versions.mix(SIEVE_EXPLAIN_NULL_ABLATION.out.versions)

    // -----------------------------------------------------------------------
    // Per-level attribution comparison: real vs null
    // -----------------------------------------------------------------------

    ch_ablation_real_variant_by_level = SIEVE_EXPLAIN_ABLATION.out.rankings.map { meta, variant_rankings, _gene, _interactions ->
        tuple(meta.level, meta, variant_rankings)
    }

    ch_ablation_null_variant_by_level = SIEVE_EXPLAIN_NULL_ABLATION.out.rankings.map { meta, variant_rankings, _gene, _interactions ->
        tuple(meta.level, variant_rankings)
    }

    ch_compare_abl_input = ch_ablation_real_variant_by_level
        .join(ch_ablation_null_variant_by_level, by: 0)
        .map { level, real_meta, real_variant_rankings, null_variant_rankings ->
            tuple(
                [id: real_meta.id, run_id: "compare_ablation_${level}", stage: 'ablation_null', level: level],
                real_variant_rankings,
                null_variant_rankings
            )
        }

    SIEVE_COMPARE_ATTRIBUTIONS_ABL(ch_compare_abl_input)
    ch_versions = ch_versions.mix(SIEVE_COMPARE_ATTRIBUTIONS_ABL.out.versions)

    // Per-level bootstrap calibration
    ch_ablation_null_npz_by_level = SIEVE_EXPLAIN_NULL_ABLATION.out.explain_dir.map { meta, explain_dir ->
        def npz = explain_dir.resolve('attributions.npz')
        tuple(meta.level, npz.exists() ? npz : [])
    }

    // The bootstrap takes the real rankings with their real-against-null significance
    // columns, which it passes through to the calibrated file.
    ch_bootstrap_abl_input = SIEVE_COMPARE_ATTRIBUTIONS_ABL.out.significance_rankings
        .map { meta, significance_csv -> tuple(meta.level, meta, significance_csv) }
        .join(ch_ablation_null_npz_by_level, by: 0)
        .map { level, compare_meta, significance_csv, null_npz ->
            tuple(
                [id: compare_meta.id, run_id: "bootstrap_ablation_${level}", stage: 'ablation_null', level: level],
                significance_csv,
                null_npz
            )
        }
        .filter { _meta, _rankings, npz -> npz != [] }

    SIEVE_BOOTSTRAP_ABL(ch_bootstrap_abl_input)
    ch_versions = ch_versions.mix(SIEVE_BOOTSTRAP_ABL.out.versions)

    // Per-level chrX bias correction
    ch_chrx_abl_input = SIEVE_COMPARE_ATTRIBUTIONS_ABL.out.significance_rankings.map { meta, significance_csv ->
        tuple(
            [id: meta.id, run_id: "correct_chrx_ablation_${meta.level}", stage: 'ablation_null', level: meta.level],
            significance_csv
        )
    }

    SIEVE_CORRECT_CHRX_BIAS_ABL(ch_chrx_abl_input)
    ch_versions = ch_versions.mix(SIEVE_CORRECT_CHRX_BIAS_ABL.out.versions)

    ch_ablation_corrected_variant_by_level = SIEVE_CORRECT_CHRX_BIAS_ABL.out.corrected.map { meta, corrected_dir ->
        tuple(meta.level, meta, corrected_dir.resolve('corrected_variant_rankings.csv'))
    }

    // -----------------------------------------------------------------------
    // Gene list generation per level
    // -----------------------------------------------------------------------

    ch_ablation_calibrated_by_level = SIEVE_BOOTSTRAP_ABL.out.calibrated.map { meta, calibrated_rankings ->
        tuple(meta.level, calibrated_rankings)
    }

    ch_gene_list_input = ch_ablation_corrected_variant_by_level
        .join(ch_ablation_calibrated_by_level, by: 0)
        .map { level, real_meta, corrected_variant_rankings, calibrated_rankings ->
            tuple(
                [id: real_meta.id, run_id: "gene_list_${level}", stage: 'ablation', level: level],
                corrected_variant_rankings,
                calibrated_rankings
            )
        }

    SIEVE_GENERATE_GENE_LIST(ch_gene_list_input)
    ch_versions = ch_versions.mix(SIEVE_GENERATE_GENE_LIST.out.versions)

    // -----------------------------------------------------------------------
    // Ranking comparison across levels and ablation plot
    // -----------------------------------------------------------------------

    // Primary: delta_rank on the bootstrap-calibrated rankings of every level
    ch_ranking_files_delta = SIEVE_BOOTSTRAP_ABL.out.calibrated
        .mix(ch_main_calib)
        .toList()
        .map { items -> checkComparisonLevels(items, 'SIEVE_ABLATION_RANKING_COMPARE_DELTA') }
        .flatMap { items -> items }
        .collectFile { meta, calibrated_rankings ->
            ["${meta.level}_calibrated_variant_rankings.csv", calibrated_rankings]
        }
        .collect()

    SIEVE_ABLATION_RANKING_COMPARE_DELTA(ch_selection_meta, ch_ranking_files_delta)
    ch_versions = ch_versions.mix(SIEVE_ABLATION_RANKING_COMPARE_DELTA.out.versions)

    // Visualisation: z_attribution on the chrX-corrected rankings of every level
    ch_ranking_files_zattr = SIEVE_CORRECT_CHRX_BIAS_ABL.out.corrected
        .mix(ch_main_corr)
        .toList()
        .map { items -> checkComparisonLevels(items, 'SIEVE_ABLATION_RANKING_COMPARE_ZATTR') }
        .flatMap { items -> items }
        .collectFile { meta, corrected_dir ->
            ["${meta.level}_sieve_variant_rankings.csv", corrected_dir.resolve('corrected_variant_rankings.csv')]
        }
        .collect()

    SIEVE_ABLATION_RANKING_COMPARE_ZATTR(ch_selection_meta, ch_ranking_files_zattr)
    ch_versions = ch_versions.mix(SIEVE_ABLATION_RANKING_COMPARE_ZATTR.out.versions)

    ch_ablation_summary_yaml = SIEVE_ABLATION_COMPARE.out.ablation_summary.map { _meta, _tsv, summary_yaml -> summary_yaml }

    SIEVE_PLOT_ABLATION_COMPARISON_DELTA(
        SIEVE_ABLATION_RANKING_COMPARE_DELTA.out.ranking_comparison.combine(ch_ablation_summary_yaml)
    )
    ch_versions = ch_versions.mix(SIEVE_PLOT_ABLATION_COMPARISON_DELTA.out.versions)

    SIEVE_PLOT_ABLATION_COMPARISON_ZATTR(
        SIEVE_ABLATION_RANKING_COMPARE_ZATTR.out.ranking_comparison.combine(ch_ablation_summary_yaml)
    )
    ch_versions = ch_versions.mix(SIEVE_PLOT_ABLATION_COMPARISON_ZATTR.out.versions)

    // -----------------------------------------------------------------------
    // Published outputs: [level, model, path under the cohort folder, source]
    // -----------------------------------------------------------------------

    ch_published = channel.empty()
        .mix(SIEVE_TRAIN_SINGLE_ABLATION.out.train_artifacts.flatMap { meta, results, config, checkpoint -> trainingPublishItems(meta.level, 'real', results, config, checkpoint) })
        .mix(SIEVE_TRAIN_SINGLE_ABLATION.out.history.map { meta, history -> tuple(meta.level, 'real', "training_histories/${meta.level}/real/training_history.yaml", history) })
        .mix(SIEVE_TRAIN_SINGLE_ABLATION.out.emissions.map { meta, emissions -> tuple(meta.level, 'real', "co2_consumption/${meta.level}/real/emissions.csv", emissions) })
        .mix(SIEVE_EXPLAIN_ABLATION.out.explain_dir.map { meta, explain_dir -> tuple(meta.level, 'real', "raw_attributions/${meta.level}/real", explain_dir) })
        .mix(SIEVE_EXPLAIN_ABLATION.out.emissions.map { meta, emissions -> tuple(meta.level, 'real', "co2_consumption/${meta.level}/real/explain_emissions.csv", emissions) })
        .mix(SIEVE_TRAIN_SINGLE_NULL_ABLATION.out.train_artifacts.flatMap { meta, results, config, checkpoint -> trainingPublishItems(meta.level, 'null', results, config, checkpoint) })
        .mix(SIEVE_TRAIN_SINGLE_NULL_ABLATION.out.history.map { meta, history -> tuple(meta.level, 'null', "training_histories/${meta.level}/null/training_history.yaml", history) })
        .mix(SIEVE_TRAIN_SINGLE_NULL_ABLATION.out.emissions.map { meta, emissions -> tuple(meta.level, 'null', "co2_consumption/${meta.level}/null/emissions.csv", emissions) })
        .mix(SIEVE_EXPLAIN_NULL_ABLATION.out.explain_dir.map { meta, explain_dir -> tuple(meta.level, 'null', "raw_attributions/${meta.level}/null", explain_dir) })
        .mix(SIEVE_EXPLAIN_NULL_ABLATION.out.emissions.map { meta, emissions -> tuple(meta.level, 'null', "co2_consumption/${meta.level}/null/explain_emissions.csv", emissions) })
        .mix(SIEVE_COMPARE_ATTRIBUTIONS_ABL.out.comparison.flatMap { meta, summary, comparison_dir ->
            [
                tuple(meta.level, '-', "ablation/${meta.level}/comparison/comparison_summary.yaml", summary),
                tuple(meta.level, '-', "ablation/${meta.level}/comparison/comparison_output", comparison_dir)
            ]
        })
        .mix(SIEVE_CORRECT_CHRX_BIAS_ABL.out.corrected.map { meta, corrected_dir -> tuple(meta.level, '-', "ablation/${meta.level}/comparison/corrected", corrected_dir) })
        .mix(SIEVE_BOOTSTRAP_ABL.out.calibrated.map { meta, calibrated -> tuple(meta.level, '-', "ablation/${meta.level}/calibrated_rankings.csv", calibrated) })
        .mix(SIEVE_BOOTSTRAP_ABL.out.gene_stats.map { meta, gene_stats -> tuple(meta.level, '-', "ablation/${meta.level}/bootstrap_gene_stats.csv", gene_stats) })
        .mix(SIEVE_BOOTSTRAP_ABL.out.summary.map { meta, summary -> tuple(meta.level, '-', "ablation/${meta.level}/bootstrap_summary.yaml", summary) })
        // The gene lists of a level taken from the main analysis are published by the main analysis
        .mix(SIEVE_GENERATE_GENE_LIST.out.gene_list_delta.map { meta, gene_list -> tuple(meta.level, '-', "ablation/${meta.level}/gene_lists/${gene_list.name}", gene_list) })
        .mix(SIEVE_GENERATE_GENE_LIST.out.gene_list_zattr.map { meta, gene_list -> tuple(meta.level, '-', "ablation/${meta.level}/gene_lists/${gene_list.name}", gene_list) })
        .mix(SIEVE_GENERATE_GENE_LIST.out.variant_rankings.map { meta, variant_csv -> tuple(meta.level, '-', "ablation/${meta.level}/gene_lists/${variant_csv.name}", variant_csv) })
        // Cross-level comparison
        .mix(SIEVE_ABLATION_COMPARE.out.ablation_summary.flatMap { _meta, ablation_tsv, ablation_yaml ->
            [ablation_tsv, ablation_yaml].collect { f -> tuple('-', '-', "ablation/comparison_levels/${f.name}", f) }
        })
        .mix(SIEVE_ABLATION_RANKING_COMPARE_DELTA.out.ranking_comparison.flatMap { _meta, jaccard_tsv, level_specific_tsv ->
            [jaccard_tsv, level_specific_tsv].collect { f -> tuple('-', '-', "ablation/comparison_levels/delta_rank/${f.name}", f) }
        })
        .mix(SIEVE_PLOT_ABLATION_COMPARISON_DELTA.out.plot.map { _meta, plot_png -> tuple('-', '-', "ablation/comparison_levels/delta_rank/${plot_png.name}", plot_png) })
        .mix(SIEVE_ABLATION_RANKING_COMPARE_ZATTR.out.ranking_comparison.flatMap { _meta, jaccard_tsv, level_specific_tsv ->
            [jaccard_tsv, level_specific_tsv].collect { f -> tuple('-', '-', "ablation/comparison_levels/z_attribution/${f.name}", f) }
        })
        .mix(SIEVE_PLOT_ABLATION_COMPARISON_ZATTR.out.plot.map { _meta, plot_png -> tuple('-', '-', "ablation/comparison_levels/z_attribution/${plot_png.name}", plot_png) })

    emit:
    published                                   = ch_published    // channel: [ val(level), val(model), val(path under the cohort folder), path(file or dir) ]
    versions                                    = ch_versions
    plot_sources                                = ch_plot_sources
}
