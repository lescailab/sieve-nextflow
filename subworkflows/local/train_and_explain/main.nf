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

    // The main analysis is published as level default_train_level of the layout:
    // ablation/<level>/, training_histories/<level>/, raw_attributions/<level>/, co2_consumption/<level>/.
    // Each published item is [level, model, path under the cohort folder, source].
    def mainLevel = params.default_train_level
    def ablationDir = "ablation/${mainLevel}"
    def historyDir = "training_histories/${mainLevel}"
    def rawDir = "raw_attributions/${mainLevel}"
    def co2Dir = "co2_consumption/${mainLevel}"
    ch_published = channel.empty()

    //
    // Best checkpoint: train CV + select, or use provided
    //
    ch_best_checkpoint_keyed = channel.empty()
    ch_best_fold_info_keyed = channel.empty()
    ch_main_selection_payload = channel.empty()

    if (needBestCheckpoint) {
        if (useProvidedBestCheckpoint) {
            ch_best_checkpoint_keyed = channel.value(
                tuple(
                    cohortMeta.id,
                    file(params.best_checkpoint, checkIfExists: true),
                    file(params.checkpoint_config, checkIfExists: true)
                )
            )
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

            ch_main_selection_payload = SIEVE_TRAIN_SINGLE_MAIN.out.selection_payload

            ch_best_checkpoint_keyed = SIEVE_TRAIN_SINGLE_MAIN.out.train_artifacts.map { meta, _results, config, model ->
                tuple(meta.id, model, config)
            }

            ch_published = ch_published
                .mix(SIEVE_TRAIN_SINGLE_MAIN.out.train_artifacts.flatMap { _meta, results, config, model ->
                    [
                        tuple(mainLevel, 'real', "${ablationDir}/real/results.yaml", results),
                        tuple(mainLevel, 'real', "${ablationDir}/real/config.yaml", config),
                        tuple(mainLevel, 'real', "${ablationDir}/real/best_model.pt", model),
                        tuple(mainLevel, 'real', "${historyDir}/real/results.yaml", results)
                    ]
                })
                .mix(SIEVE_TRAIN_SINGLE_MAIN.out.history.map { _meta, history -> tuple(mainLevel, 'real', "${historyDir}/real/training_history.yaml", history) })
                .mix(SIEVE_TRAIN_SINGLE_MAIN.out.emissions.map { _meta, emissions -> tuple(mainLevel, 'real', "${co2Dir}/real/emissions.csv", emissions) })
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

            ch_best_fold_info_keyed = SIEVE_SELECT_BEST_CHECKPOINT.out.best_fold_info.map { meta, fold_info ->
                tuple(meta.id, fold_info)
            }

            ch_main_selection_payload = SIEVE_SELECT_BEST_CHECKPOINT.out.selection_payload

            // Selected fold: model, config and fold_info.yaml in ablation/<level>/real/, its training
            // history in training_histories/<level>/real/. Every fold, the CV results and the run
            // folder sieve-train writes (cv_run/) in training_histories/<level>/real_cv/.
            ch_best_fold_history = SIEVE_SELECT_BEST_CHECKPOINT.out.best_checkpoint
                .map { meta, _checkpoint, _config, fold_id, _summary -> tuple(meta.id, fold_id.text.trim()) }
                .join(SIEVE_TRAIN_CV.out.cv_bundle.map { meta, cv_output, _cv_results -> tuple(meta.id, cv_output) }, by: 0)
                .map { _key, fold_id, cv_output -> cv_output.resolve(fold_id).resolve('training_history.yaml') }

            ch_published = ch_published
                .mix(SIEVE_SELECT_BEST_CHECKPOINT.out.best_checkpoint.flatMap { _meta, checkpoint, fold_config, _fold_id, cv_summary ->
                    [
                        tuple(mainLevel, 'real', "${ablationDir}/real/best_model.pt", checkpoint),
                        tuple(mainLevel, 'real', "${ablationDir}/real/config.yaml", fold_config),
                        tuple(mainLevel, 'real', "${ablationDir}/real/cv_folds_summary.tsv", cv_summary)
                    ]
                })
                .mix(SIEVE_SELECT_BEST_CHECKPOINT.out.best_fold_info.flatMap { _meta, fold_info ->
                    [
                        tuple(mainLevel, 'real', "${ablationDir}/real/fold_info.yaml", fold_info),
                        tuple(mainLevel, 'real', "${historyDir}/real/fold_info.yaml", fold_info)
                    ]
                })
                .mix(ch_best_fold_history.map { history -> tuple(mainLevel, 'real', "${historyDir}/real/training_history.yaml", history) })
                .mix(SIEVE_TRAIN_CV.out.fold_dirs.flatMap { _meta, fold_dirs ->
                    [fold_dirs].flatten().collect { fold_dir -> tuple(mainLevel, 'real', "${historyDir}/real_cv/${fold_dir.name}", fold_dir) }
                })
                .mix(SIEVE_TRAIN_CV.out.cv_bundle.flatMap { _meta, cv_output, cv_results ->
                    def cvRun = cv_output.resolve('cv_run')
                    def items = [tuple(mainLevel, 'real', "${historyDir}/real_cv/cv_results.yaml", cv_results)]
                    if (cvRun.exists()) {
                        items << tuple(mainLevel, 'real', "${historyDir}/real_cv/cv_run", cvRun)
                    }
                    items
                })
                .mix(SIEVE_TRAIN_CV.out.emissions.map { _meta, emissions -> tuple(mainLevel, 'real', "${co2Dir}/real/emissions.csv", emissions) })
        }
    }

    //
    // Explain real data
    //
    ch_real_rankings = channel.empty()
    ch_real_variant_keyed = channel.empty()
    ch_real_gene_keyed = channel.empty()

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

        ch_published = ch_published
            .mix(SIEVE_EXPLAIN_REAL.out.explain_dir.map { _meta, explain_dir -> tuple(mainLevel, 'real', "${rawDir}/real", explain_dir) })
            .mix(SIEVE_EXPLAIN_REAL.out.emissions.map { _meta, emissions -> tuple(mainLevel, 'real', "${co2Dir}/real/explain_emissions.csv", emissions) })

        ch_real_rankings = SIEVE_EXPLAIN_REAL.out.rankings
        ch_real_variant_keyed = ch_real_rankings.map { meta, variant_rankings, _gene_rankings, _interactions ->
            tuple(meta.id, variant_rankings)
        }
        ch_real_gene_keyed = ch_real_rankings.map { meta, _variant_rankings, gene_rankings, _interactions ->
            tuple(meta.id, gene_rankings)
        }
    }

    //
    // Null baseline: create null data, train, explain, compare attributions, bootstrap calibration, chrX correction
    //
    ch_null_preprocessed_keyed = channel.empty()
    ch_null_attributions_npz = channel.value([])
    ch_null_variant_rankings = channel.value([])
    ch_main_corrected = channel.empty()
    ch_main_calibrated = channel.empty()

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

        ch_published = ch_published.mix(SIEVE_CHECK_NULL_DESIGN.out.report.map { _meta, report -> tuple('-', 'null', "data/null_dataset/${report.name}", report) })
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
        ch_published = ch_published.mix(SIEVE_CREATE_NULL_BASELINE.out.creation_log.map { _meta, creation_log -> tuple('-', 'null', "data/null_dataset/${creation_log.name}", creation_log) })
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

        ch_published = ch_published
            .mix(SIEVE_TRAIN_SINGLE_NULL.out.train_artifacts.flatMap { _meta, null_results, null_config, null_model ->
                [
                    tuple(mainLevel, 'null', "${ablationDir}/null/results.yaml", null_results),
                    tuple(mainLevel, 'null', "${ablationDir}/null/config.yaml", null_config),
                    tuple(mainLevel, 'null', "${ablationDir}/null/best_model.pt", null_model),
                    tuple(mainLevel, 'null', "${historyDir}/null/results.yaml", null_results)
                ]
            })
            .mix(SIEVE_TRAIN_SINGLE_NULL.out.history.map { _meta, null_history -> tuple(mainLevel, 'null', "${historyDir}/null/training_history.yaml", null_history) })
            .mix(ch_created_null.map { preprocessed_null -> tuple('-', 'null', "data/null_dataset/${preprocessed_null.name}", preprocessed_null) })
            .mix(SIEVE_TRAIN_SINGLE_NULL.out.emissions.map { _meta, emissions -> tuple(mainLevel, 'null', "${co2Dir}/null/emissions.csv", emissions) })
            .mix(SIEVE_EXPLAIN_NULL.out.explain_dir.map { _meta, null_explain_dir -> tuple(mainLevel, 'null', "${rawDir}/null", null_explain_dir) })
            .mix(SIEVE_EXPLAIN_NULL.out.emissions.map { _meta, emissions -> tuple(mainLevel, 'null', "${co2Dir}/null/explain_emissions.csv", emissions) })
            .mix(SIEVE_COMPARE_ATTRIBUTIONS_RAW.out.comparison.flatMap { _meta, comparison_summary, comparison_dir ->
                [
                    tuple(mainLevel, '-', "${ablationDir}/comparison/comparison_summary.yaml", comparison_summary),
                    tuple(mainLevel, '-', "${ablationDir}/comparison/comparison_output", comparison_dir)
                ]
            })
            .mix(SIEVE_CORRECT_CHRX_BIAS.out.corrected.map { _meta, corrected_dir -> tuple(mainLevel, '-', "${ablationDir}/comparison/corrected", corrected_dir) })
            .mix(SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.calibrated.map { _meta, calibrated_csv -> tuple(mainLevel, '-', "${ablationDir}/calibrated_rankings.csv", calibrated_csv) })
            .mix(SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.gene_stats.map { _meta, gene_stats -> tuple(mainLevel, '-', "${ablationDir}/bootstrap_gene_stats.csv", gene_stats) })
            .mix(SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.summary.map { _meta, summary -> tuple(mainLevel, '-', "${ablationDir}/bootstrap_summary.yaml", summary) })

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

        // The main analysis's gene lists are the primary discovery result
        ch_published = ch_published
            .mix(SIEVE_GENERATE_GENE_LIST.out.gene_list_delta.map { _meta, gene_list -> tuple(mainLevel, '-', "${ablationDir}/gene_lists/${gene_list.name}", gene_list) })
            .mix(SIEVE_GENERATE_GENE_LIST.out.gene_list_zattr.map { _meta, gene_list -> tuple(mainLevel, '-', "${ablationDir}/gene_lists/${gene_list.name}", gene_list) })
            .mix(SIEVE_GENERATE_GENE_LIST.out.variant_rankings.map { _meta, variant_csv -> tuple(mainLevel, '-', "${ablationDir}/gene_lists/${variant_csv.name}", variant_csv) })

        // Outputs at default_train_level, with meta.level, for the ablation's cross-level steps
        ch_main_corrected = SIEVE_CORRECT_CHRX_BIAS.out.corrected
        ch_main_calibrated = SIEVE_BOOTSTRAP_NULL_CALIBRATION.out.calibrated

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
    published                          = ch_published                          // channel: [ val(level), val(model), val(path under the cohort folder), path(file or dir) ]
    null_attributions_npz              = ch_null_attributions_npz              // channel: path(npz) or val([])
    null_variant_rankings              = ch_null_variant_rankings              // channel: path(rankings) or val([])
    main_selection_payload             = ch_main_selection_payload             // channel: [ val(meta), path(selection payload dir) ] of the best fold or single training
    main_corrected                     = ch_main_corrected                     // channel: [ val(meta), path(corrected dir) ]
    main_calibrated                    = ch_main_calibrated                    // channel: [ val(meta), path(calibrated_rankings.csv) ]
    versions                           = ch_versions                           // channel: path(versions.yml)
    plot_sources                       = ch_plot_sources                        // channel: path(plot_files)
}
