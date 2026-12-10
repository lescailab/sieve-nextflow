//
// Subworkflow: Train CV, select best checkpoint, explain real data, null baseline comparison
//

include { SIEVE_TRAIN_CV                                                            } from '../../../modules/local/sieve/train_cv/main'
include { SIEVE_TRAIN_SINGLE as SIEVE_TRAIN_SINGLE_MAIN                             } from '../../../modules/local/sieve/train_single/main'
include { SIEVE_SELECT_BEST_CHECKPOINT                                              } from '../../../modules/local/sieve/select_best_checkpoint/main'
include { SIEVE_EXPLAIN as SIEVE_EXPLAIN_REAL                                       } from '../../../modules/local/sieve/explain/main'
include { SIEVE_CREATE_NULL_BASELINE                                                } from '../../../modules/local/sieve/create_null_baseline/main'
include { SIEVE_CHECK_NULL_DESIGN                                                   } from '../../../modules/local/sieve/check_null_design/main'
include { SIEVE_TRAIN_SINGLE as SIEVE_TRAIN_SINGLE_NULL                             } from '../../../modules/local/sieve/train_single/main'
include { SIEVE_EXPLAIN as SIEVE_EXPLAIN_NULL                                       } from '../../../modules/local/sieve/explain/main'
include { SIEVE_COMPARE_ATTRIBUTIONS as SIEVE_COMPARE_ATTRIBUTIONS_RAW              } from '../../../modules/local/sieve/compare_attributions/main'
include { SIEVE_BOOTSTRAP_NULL_CALIBRATION                                          } from '../../../modules/local/sieve/bootstrap_null_calibration/main'
include { SIEVE_CORRECT_CHRX_BIAS                                                   } from '../../../modules/local/sieve/correct_chrx_bias/main'
include { SIEVE_GENERATE_GENE_LIST                                                  } from '../../../modules/local/sieve/generate_gene_list/main'
include { effectiveNumPcs; resolveExecuteSteps } from '../../../lib/sieve_helpers'

workflow TRAIN_AND_EXPLAIN {

    take:
    _ch_selection_meta         // channel: val([id: cohort_id])
    ch_preprocessed_keyed      // channel: [ val(cohort_id), path(preprocessed) ]
    ch_sex_map_keyed           // channel: [ val(cohort_id), path(sex_map) ]
    ch_best_params_map_keyed   // channel: [ val(cohort_id), val(resolved training params) ]
    ch_pc_map_keyed            // channel: [ val(cohort_id), path(pc_map) or [] ]

    main:

    ch_versions = channel.empty()
    ch_plot_sources = channel.empty()

    def cohortMeta = [id: params.cohort_id ?: 'cohort']

    def selectedSteps = resolveExecuteSteps(params.execute_step)

    def targetCv = selectedSteps.contains('cv')
    def targetExplain = selectedSteps.contains('explain')
    def targetNull = selectedSteps.contains('null')
    def targetAblation = selectedSteps.contains('ablation')
    def targetEpistasis = selectedSteps.contains('epistasis')
    def targetValidation = selectedSteps.contains('validation')

    def useProvidedBestCheckpoint = (params.best_checkpoint && params.checkpoint_config) as boolean

    def needExplain = targetExplain || targetEpistasis || targetValidation || targetNull
    def needBestCheckpoint = targetCv || needExplain

    def numPcs = effectiveNumPcs(params)

    def runSingleTrainingForMain = (params.cv_folds as Integer ?: 5) <= 1

    //
    // Best checkpoint: train CV + select, or use provided
    //
    ch_best_checkpoint_keyed = channel.empty()
    ch_best_fold_info_keyed = channel.empty()
    ch_main_selection_payload = channel.empty()
    ch_published_co2 = channel.empty()
    ch_published_null_dataset = channel.empty()
    ch_published_best_model = channel.empty()
    ch_published_cv_folds = channel.empty()

    if (needBestCheckpoint) {
        if (useProvidedBestCheckpoint) {
            ch_best_checkpoint_keyed = channel.value(
                tuple(
                    cohortMeta.id,
                    file(params.best_checkpoint, checkIfExists: true),
                    file(params.checkpoint_config, checkIfExists: true)
                )
            )

            ch_published_best_model = ch_best_checkpoint_keyed.map { _cohort_id, checkpoint, config ->
                [checkpoint, config]
            }
        } else if (runSingleTrainingForMain) {
            //
            // Single-training mode: cv_folds <= 1 → bypass CV and select-best-checkpoint,
            // run one SIEVE_TRAIN_SINGLE pass on the best params using --val_split.
            //
            ch_single_main_spec = channel.value(
                tuple(
                    cohortMeta.id,
                    [id: cohortMeta.id, run_id: 'train_main', stage: 'cv', level: params.default_train_level],
                    params.default_train_level,
                    params.val_split
                )
            )

            ch_single_main_input = ch_single_main_spec
                .join(ch_preprocessed_keyed, by: 0)
                .join(ch_sex_map_keyed, by: 0)
                .join(ch_best_params_map_keyed, by: 0)
                .join(ch_pc_map_keyed, by: 0)
                .map { _key, meta, level, val_split, preprocessed, sex_map, best_params_map, pc_map ->
                    def mergedParams = new LinkedHashMap(best_params_map)
                    mergedParams.put('annotation_level', level)
                    tuple(meta, preprocessed, sex_map, mergedParams, level, val_split, [], pc_map)
                }

            SIEVE_TRAIN_SINGLE_MAIN(ch_single_main_input)
            ch_versions = ch_versions.mix(SIEVE_TRAIN_SINGLE_MAIN.out.versions)
            ch_plot_sources = ch_plot_sources.mix(SIEVE_TRAIN_SINGLE_MAIN.out.selection_payload.map { _meta, run_dir -> run_dir })

            ch_published_co2 = ch_published_co2.mix(SIEVE_TRAIN_SINGLE_MAIN.out.emissions.map { _meta, emissions -> emissions })
            ch_main_selection_payload = SIEVE_TRAIN_SINGLE_MAIN.out.selection_payload

            ch_best_checkpoint_keyed = SIEVE_TRAIN_SINGLE_MAIN.out.train_artifacts.map { meta, _results, config, model ->
                tuple(meta.id, model, config)
            }

            ch_published_best_model = SIEVE_TRAIN_SINGLE_MAIN.out.train_artifacts.map { _meta, results, config, model ->
                [model, config, results]
            }
        } else {
            ch_cv_spec = channel.value(
                tuple(
                    cohortMeta.id,
                    [id: cohortMeta.id, run_id: 'cv_main', stage: 'cv', level: params.default_train_level],
                    params.default_train_level,
                    params.cv_folds
                )
            )

            ch_cv_input = ch_cv_spec
                .join(ch_preprocessed_keyed, by: 0)
                .join(ch_sex_map_keyed, by: 0)
                .join(ch_best_params_map_keyed, by: 0)
                .join(ch_pc_map_keyed, by: 0)
                .map { _key, meta, level, cv_folds, preprocessed, sex_map, best_params_map, pc_map ->
                    tuple(meta, preprocessed, sex_map, best_params_map, level, cv_folds, pc_map)
                }

            SIEVE_TRAIN_CV(ch_cv_input)
            ch_versions = ch_versions.mix(SIEVE_TRAIN_CV.out.versions)
            ch_plot_sources = ch_plot_sources.mix(SIEVE_TRAIN_CV.out.cv_bundle.map { _meta, cv_output, _cv_results -> cv_output })

            SIEVE_SELECT_BEST_CHECKPOINT(SIEVE_TRAIN_CV.out.cv_bundle)
            ch_versions = ch_versions.mix(SIEVE_SELECT_BEST_CHECKPOINT.out.versions)

            ch_best_checkpoint_keyed = SIEVE_SELECT_BEST_CHECKPOINT.out.best_checkpoint.map { meta, checkpoint, config, _fold_id, _summary ->
                tuple(meta.id, checkpoint, config)
            }

            ch_published_co2 = ch_published_co2.mix(SIEVE_TRAIN_CV.out.emissions.map { _meta, emissions -> emissions })

            ch_best_fold_info_keyed = SIEVE_SELECT_BEST_CHECKPOINT.out.best_fold_info.map { meta, fold_info ->
                tuple(meta.id, fold_info)
            }

            ch_main_selection_payload = SIEVE_SELECT_BEST_CHECKPOINT.out.selection_payload

            ch_published_best_model = SIEVE_SELECT_BEST_CHECKPOINT.out.best_checkpoint.map { _meta, checkpoint, fold_config, _fold_id, cv_summary ->
                [checkpoint, fold_config, cv_summary]
            }

            ch_published_cv_folds = SIEVE_TRAIN_CV.out.cv_bundle.map { _meta, cv_output, _cv_results ->
                cv_output
            }
        }
    }

    //
    // Explain real data
    //
    ch_real_rankings = channel.empty()
    ch_real_variant_keyed = channel.empty()
    ch_real_gene_keyed = channel.empty()
    ch_published_explainability_best = channel.empty()

    if (needExplain) {
        ch_explain_real_input = ch_best_checkpoint_keyed
            .join(ch_preprocessed_keyed, by: 0)
            .join(ch_pc_map_keyed, by: 0)
            .join(ch_sex_map_keyed, by: 0)
            .map { key, checkpoint, config, preprocessed, pc_map, sex_map ->
                tuple([id: key, run_id: 'explain_real', stage: 'explain', level: params.default_train_level], checkpoint, config, preprocessed, false, pc_map, numPcs, sex_map)
            }

        SIEVE_EXPLAIN_REAL(ch_explain_real_input)
        ch_versions = ch_versions.mix(SIEVE_EXPLAIN_REAL.out.versions)
        ch_plot_sources = ch_plot_sources.mix(SIEVE_EXPLAIN_REAL.out.explain_dir.map { _meta, explain_dir -> explain_dir })

        ch_published_co2 = ch_published_co2.mix(SIEVE_EXPLAIN_REAL.out.emissions.map { _meta, emissions -> emissions })

        ch_real_rankings = SIEVE_EXPLAIN_REAL.out.rankings
        ch_real_variant_keyed = ch_real_rankings.map { meta, variant_rankings, _gene_rankings, _interactions ->
            tuple(meta.id, variant_rankings)
        }
        ch_real_gene_keyed = ch_real_rankings.map { meta, _variant_rankings, gene_rankings, _interactions ->
            tuple(meta.id, gene_rankings)
        }
        ch_published_explainability_best = SIEVE_EXPLAIN_REAL.out.explain_dir.map { _meta, explain_dir ->
            explain_dir
        }
    }

    //
    // Null baseline: create null data, train, explain, compare attributions, bootstrap calibration, chrX correction
    //
    ch_null_preprocessed_keyed = channel.empty()
    ch_published_null_model = channel.empty()
    ch_published_null_attributions = channel.empty()
    ch_published_null_comparison = channel.empty()
    ch_published_null_comparison_corrected = channel.empty()
    ch_published_bootstrap_calibration = channel.empty()
    ch_published_gene_list_delta = channel.empty()
    ch_published_gene_list_zattr = channel.empty()
    ch_published_variant_significance = channel.empty()
    ch_null_attributions_npz = channel.value([])
    ch_null_variant_rankings = channel.value([])
    ch_main_corrected = channel.empty()
    ch_main_calibrated = channel.empty()
    ch_main_gene_list_delta = channel.empty()
    ch_main_gene_list_zattr = channel.empty()
    ch_main_variant_significance = channel.empty()

    ch_created_null = channel.empty()

    if ((targetNull || targetAblation) && params.null_data) {
        // Provided null: used only after it passes the design check.
        log.info('Using the null tensor given with --null_data; null_seed and null_n_strata do not apply.')
        def providedNull = file(params.null_data, checkIfExists: true)
        ch_null_check_input = ch_preprocessed_keyed
            .join(ch_pc_map_keyed, by: 0)
            .map { cohort_id, preprocessed, pc_map ->
                tuple([id: cohort_id, run_id: 'null_design_check', stage: 'null_baseline'], preprocessed, providedNull, pc_map, numPcs)
            }

        SIEVE_CHECK_NULL_DESIGN(ch_null_check_input)
        ch_versions = ch_versions.mix(SIEVE_CHECK_NULL_DESIGN.out.versions)

        ch_published_null_dataset = SIEVE_CHECK_NULL_DESIGN.out.report.map { _meta, report -> report }
        ch_null_preprocessed_keyed = SIEVE_CHECK_NULL_DESIGN.out.report.map { meta, _report ->
            tuple(meta.id, providedNull)
        }
    } else if (targetNull || targetAblation) {
        ch_null_baseline_input = ch_preprocessed_keyed
            .join(ch_pc_map_keyed, by: 0)
            .map { cohort_id, preprocessed, pc_map ->
                tuple([id: cohort_id, run_id: 'null_baseline_dataset', stage: 'null_baseline'], preprocessed, params.null_seed, pc_map, numPcs, params.null_n_strata as Integer)
            }

        SIEVE_CREATE_NULL_BASELINE(ch_null_baseline_input)
        ch_versions = ch_versions.mix(SIEVE_CREATE_NULL_BASELINE.out.versions)

        ch_created_null = SIEVE_CREATE_NULL_BASELINE.out.null_preprocessed.map { _meta, preprocessed_null -> preprocessed_null }
        ch_published_null_dataset = SIEVE_CREATE_NULL_BASELINE.out.creation_log.map { _meta, creation_log -> creation_log }
        ch_null_preprocessed_keyed = SIEVE_CREATE_NULL_BASELINE.out.null_preprocessed.map { meta, preprocessed_null ->
            tuple(meta.id, preprocessed_null)
        }
    }

    if (targetNull) {
        // The null model trains on the partition of the selected real fold, so
        // real and null models differ only in the labels. The partition exists
        // only when this run trains the real model by cross-validation.
        def nullUsesFoldSplit = params.null_use_best_fold_split && !useProvidedBestCheckpoint && !runSingleTrainingForMain
        if (params.null_use_best_fold_split && !nullUsesFoldSplit) {
            log.warn('null_use_best_fold_split is set, but this run has no cross-validation fold to take the partition from; the null model uses a random split with val_split instead.')
        }
        ch_null_split_keyed = nullUsesFoldSplit ? ch_best_fold_info_keyed : channel.value(tuple(cohortMeta.id, []))

        ch_null_train_spec = channel.value(
            tuple(
                cohortMeta.id,
                [id: cohortMeta.id, run_id: 'null_train', stage: 'null_baseline', level: params.default_train_level],
                params.default_train_level,
                params.val_split
            )
        )

        ch_null_train_input = ch_null_train_spec
            .join(ch_null_preprocessed_keyed, by: 0)
            .join(ch_sex_map_keyed, by: 0)
            .join(ch_best_params_map_keyed, by: 0)
            .join(ch_null_split_keyed, by: 0)
            .join(ch_pc_map_keyed, by: 0)
            .map { _key, meta, level, val_split, preprocessed_null, sex_map, best_params_map, split_file, pc_map ->
                def nullParams = new LinkedHashMap(best_params_map)
                nullParams.put('annotation_level', level)
                tuple(meta, preprocessed_null, sex_map, nullParams, level, val_split, split_file, pc_map)
            }

        SIEVE_TRAIN_SINGLE_NULL(ch_null_train_input)
        ch_versions = ch_versions.mix(SIEVE_TRAIN_SINGLE_NULL.out.versions)

        ch_published_co2 = ch_published_co2.mix(SIEVE_TRAIN_SINGLE_NULL.out.emissions.map { _meta, emissions -> emissions })

        ch_null_model_keyed = SIEVE_TRAIN_SINGLE_NULL.out.train_artifacts.map { meta, _results, config, model ->
            tuple(meta.id, model, config)
        }

        ch_null_explain_input = ch_null_model_keyed
            .join(ch_null_preprocessed_keyed, by: 0)
            .join(ch_pc_map_keyed, by: 0)
            .join(ch_sex_map_keyed, by: 0)
            .map { key, checkpoint, config, preprocessed_null, pc_map, sex_map ->
                tuple([id: key, run_id: 'explain_null', stage: 'null_baseline', level: params.default_train_level], checkpoint, config, preprocessed_null, true, pc_map, numPcs, sex_map)
            }

        SIEVE_EXPLAIN_NULL(ch_null_explain_input)
        ch_versions = ch_versions.mix(SIEVE_EXPLAIN_NULL.out.versions)
        ch_published_co2 = ch_published_co2.mix(SIEVE_EXPLAIN_NULL.out.emissions.map { _meta, emissions -> emissions })

        ch_null_variant_keyed = SIEVE_EXPLAIN_NULL.out.rankings.map { meta, variant_rankings, _gene_rankings, _interactions ->
            tuple(meta.id, variant_rankings)
        }

        // Compare real vs null attributions
        ch_compare_attributions_input = ch_real_variant_keyed
            .join(ch_null_variant_keyed, by: 0)
            .map { key, real_variant_rankings, null_variant_rankings ->
                tuple([id: key, run_id: 'compare_attributions', stage: 'null_baseline', level: params.default_train_level], real_variant_rankings, null_variant_rankings)
            }

        SIEVE_COMPARE_ATTRIBUTIONS_RAW(ch_compare_attributions_input)
        ch_versions = ch_versions.mix(SIEVE_COMPARE_ATTRIBUTIONS_RAW.out.versions)
        ch_plot_sources = ch_plot_sources.mix(SIEVE_COMPARE_ATTRIBUTIONS_RAW.out.comparison.map { _meta, _summary, comparison_dir -> comparison_dir })

        // Bootstrap null calibration
        ch_null_npz_for_bootstrap = SIEVE_EXPLAIN_NULL.out.explain_dir.map { meta, explain_dir ->
            def npz = explain_dir.resolve('attributions.npz')
            tuple(meta.id, npz.exists() ? npz : [])
        }

        // The bootstrap takes the real rankings with their real-against-null significance
        // columns, which it passes through to the calibrated file.
        ch_bootstrap_input = SIEVE_COMPARE_ATTRIBUTIONS_RAW.out.significance_rankings
            .map { meta, significance_csv -> tuple(meta.id, significance_csv) }
            .join(ch_null_npz_for_bootstrap, by: 0)
            .map { key, significance_csv, null_npz ->
                tuple([id: key, run_id: 'bootstrap_calibration', stage: 'null_baseline', level: params.default_train_level], significance_csv, null_npz)
            }
            .filter { _meta, _rankings, npz -> npz != [] }

        SIEVE_BOOTSTRAP_NULL_CALIBRATION(ch_bootstrap_input)
        ch_versions = ch_versions.mix(SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.versions)

        // ChrX bias correction applied to significance rankings from raw comparison
        ch_chrx_input = SIEVE_COMPARE_ATTRIBUTIONS_RAW.out.significance_rankings.map { meta, significance_csv ->
            tuple([id: meta.id, run_id: 'correct_chrx', stage: 'null_baseline', level: params.default_train_level], significance_csv)
        }

        SIEVE_CORRECT_CHRX_BIAS(ch_chrx_input)
        ch_versions = ch_versions.mix(SIEVE_CORRECT_CHRX_BIAS.out.versions)

        ch_published_null_model = SIEVE_TRAIN_SINGLE_NULL.out.train_artifacts
            .map { _meta, null_results, null_config, null_model ->
                [null_model, null_config, null_results]
            }
            .mix(
                SIEVE_TRAIN_SINGLE_NULL.out.history.map { _meta, null_history ->
                    null_history
                }
            )
            .mix(ch_created_null)

        ch_published_null_attributions = SIEVE_EXPLAIN_NULL.out.explain_dir.map { _meta, null_explain_dir ->
            null_explain_dir
        }

        ch_published_null_comparison = SIEVE_COMPARE_ATTRIBUTIONS_RAW.out.comparison.map { _meta, comparison_summary, comparison_dir ->
            [comparison_summary, comparison_dir]
        }

        ch_published_null_comparison_corrected = SIEVE_CORRECT_CHRX_BIAS.out.corrected.map { _meta, corrected_dir ->
            corrected_dir
        }

        ch_published_bootstrap_calibration = SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.calibrated.map { _meta, calibrated_csv ->
            calibrated_csv
        }

        //
        // Primary top-k selection: delta-rank-based gene/variant lists from bootstrap calibration
        // (z-attribution-based gene list is also produced as a secondary diagnostic output).
        //
        ch_main_corrected_keyed = SIEVE_CORRECT_CHRX_BIAS.out.corrected.map { meta, corrected_dir ->
            tuple(meta.id, meta, corrected_dir.resolve('corrected_variant_rankings.csv'))
        }

        ch_main_calibrated_keyed = SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.calibrated.map { meta, calibrated_csv ->
            tuple(meta.id, calibrated_csv)
        }

        ch_gene_list_main_input = ch_main_corrected_keyed
            .join(ch_main_calibrated_keyed, by: 0)
            .map { key, corrected_meta, corrected_variant_rankings, calibrated_csv ->
                tuple(
                    [id: key, run_id: 'gene_list_main', stage: 'discovery', level: corrected_meta.level ?: params.default_train_level],
                    corrected_variant_rankings,
                    calibrated_csv
                )
            }

        SIEVE_GENERATE_GENE_LIST(ch_gene_list_main_input)
        ch_versions = ch_versions.mix(SIEVE_GENERATE_GENE_LIST.out.versions)

        ch_published_gene_list_delta = SIEVE_GENERATE_GENE_LIST.out.gene_list_delta.map { _meta, gene_list -> gene_list }
        ch_published_gene_list_zattr = SIEVE_GENERATE_GENE_LIST.out.gene_list_zattr.map { _meta, gene_list -> gene_list }
        ch_published_variant_significance = SIEVE_GENERATE_GENE_LIST.out.variant_rankings.map { _meta, variant_csv -> variant_csv }

        // Outputs at default_train_level, with meta.level, for the ablation's cross-level steps
        ch_main_corrected = SIEVE_CORRECT_CHRX_BIAS.out.corrected
        ch_main_calibrated = SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.calibrated
        ch_main_gene_list_delta = SIEVE_GENERATE_GENE_LIST.out.gene_list_delta
        ch_main_gene_list_zattr = SIEVE_GENERATE_GENE_LIST.out.gene_list_zattr
        ch_main_variant_significance = SIEVE_GENERATE_GENE_LIST.out.variant_rankings

        // Channels for downstream subworkflows
        ch_null_attributions_npz = SIEVE_EXPLAIN_NULL.out.explain_dir.map { _meta, explain_dir ->
            def npz = explain_dir.resolve('attributions.npz')
            npz.exists() ? npz : []
        }

        ch_null_variant_rankings = SIEVE_EXPLAIN_NULL.out.rankings.map { _meta, variant_rankings, _gene_rankings, _interactions -> variant_rankings }
    }

    emit:
    best_checkpoint_keyed              = ch_best_checkpoint_keyed              // channel: [ val(cohort_id), path(checkpoint), path(config) ]
    best_fold_info_keyed               = ch_best_fold_info_keyed               // channel: [ val(cohort_id), path(best_fold_info.yaml) ] or empty
    real_rankings                      = ch_real_rankings                      // channel: [ val(meta), path(variant), path(gene), path(interactions) ]
    null_preprocessed_keyed            = ch_null_preprocessed_keyed            // channel: [ val(cohort_id), path(preprocessed_null) ]
    published_best_model               = ch_published_best_model               // channel: publish files
    published_cv_folds                 = ch_published_cv_folds                 // channel: path(cv_output dir)
    published_co2                      = ch_published_co2                      // channel: path(emissions.csv)
    published_null_dataset             = ch_published_null_dataset             // channel: path(null_creation.log or null_design_check.tsv)
    published_explainability_best      = ch_published_explainability_best      // channel: path(explain_dir)
    published_null_model               = ch_published_null_model               // channel: publish files
    published_null_attributions        = ch_published_null_attributions        // channel: path(null_explain_dir)
    published_null_comparison          = ch_published_null_comparison          // channel: publish files
    published_null_comparison_corrected = ch_published_null_comparison_corrected // channel: path(corrected dir)
    published_bootstrap_calibration    = ch_published_bootstrap_calibration    // channel: path(calibrated csv)
    published_gene_list_delta          = ch_published_gene_list_delta          // channel: path(gene_list_by_delta_rank.tsv) — primary top-k selector
    published_gene_list_zattr          = ch_published_gene_list_zattr          // channel: path(gene_list_by_z_attribution.tsv) — secondary diagnostic
    published_variant_significance     = ch_published_variant_significance     // channel: path(variant_significance_rankings.csv)
    null_attributions_npz              = ch_null_attributions_npz              // channel: path(npz) or val([])
    null_variant_rankings              = ch_null_variant_rankings              // channel: path(rankings) or val([])
    main_selection_payload             = ch_main_selection_payload             // channel: [ val(meta), path(selection payload dir) ] of the best fold or single training
    main_corrected                     = ch_main_corrected                     // channel: [ val(meta), path(corrected dir) ]
    main_calibrated                    = ch_main_calibrated                    // channel: [ val(meta), path(calibrated_rankings.csv) ]
    main_gene_list_delta               = ch_main_gene_list_delta               // channel: [ val(meta), path(gene list) ]
    main_gene_list_zattr               = ch_main_gene_list_zattr               // channel: [ val(meta), path(gene list) ]
    main_variant_significance          = ch_main_variant_significance          // channel: [ val(meta), path(variant_significance_rankings.csv) ]
    versions                           = ch_versions                           // channel: path(versions.yml)
    plot_sources                       = ch_plot_sources                        // channel: path(plot_files)
}
