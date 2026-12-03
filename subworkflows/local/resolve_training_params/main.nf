//
// Subworkflow: resolve the training hyperparameters from one of three sources
//   1. a file given with --best_params (or --checkpoint_config), such as a
//      sieve-train config.yaml: the grid search is skipped;
//   2. --train_lr, --train_lambda_attr and --train_latent_dim given at launch:
//      the grid search is skipped;
//   3. otherwise the grid search, followed by selection of the best run.
// Every source ends in the same channel, so downstream training steps do not
// depend on how the values were obtained.
//

include { SIEVE_EMIT_BEST_PARAMS                        } from '../../../modules/local/sieve/emit_best_params/main'
include { SIEVE_TRAIN_SINGLE as SIEVE_TRAIN_SINGLE_GRID } from '../../../modules/local/sieve/train_single/main'
include { SIEVE_SELECT_BEST_PARAMS                      } from '../../../modules/local/sieve/select_best_params/main'
include { buildTrainingGrid; buildFixedTrainingParams; effectiveNumPcs; extractTrainingParams; gridSearchKeys; hasFixedTrainingParams; readYamlValue; resolveTrainingParams } from '../../../lib/sieve_helpers'

workflow RESOLVE_TRAINING_PARAMS {

    take:
    ch_selection_meta      // channel: val([id: cohort_id])
    ch_preprocessed_keyed  // channel: [ val(cohort_id), path(preprocessed) ]
    ch_sex_map_keyed       // channel: [ val(cohort_id), path(sex_map) ]
    ch_pc_map_keyed        // channel: [ val(cohort_id), path(pc_map) or [] ]

    main:

    ch_versions = channel.empty()
    ch_plot_sources = channel.empty()

    def cohortMeta = [id: params.cohort_id ?: 'cohort']
    def providedParamsFile = params.best_params ?: ((params.best_checkpoint && params.checkpoint_config) ? params.checkpoint_config : null)
    def fromGrid = false

    ch_best_params_path_keyed = channel.empty()
    ch_published_co2 = channel.empty()

    if (providedParamsFile) {
        def paramsFile = file(providedParamsFile, checkIfExists: true)
        // The PC design is set at launch; a different value in the file is ignored.
        def fileNumPcs = readYamlValue(paramsFile, 'num_pcs')
        def runNumPcs = effectiveNumPcs(params)
        if (fileNumPcs != null && (fileNumPcs as Integer) != runNumPcs) {
            log.warn("${paramsFile.name} sets num_pcs: ${fileNumPcs}; this run uses num_pcs = ${runNumPcs} from the pipeline parameters.")
        }
        ch_best_params_path_keyed = channel.value(tuple(cohortMeta.id, paramsFile))
    } else if (hasFixedTrainingParams(params)) {
        def fixedParams = buildFixedTrainingParams(resolveTrainingParams([:], params), params)

        SIEVE_EMIT_BEST_PARAMS(channel.value(tuple([id: cohortMeta.id], fixedParams)))
        ch_versions = ch_versions.mix(SIEVE_EMIT_BEST_PARAMS.out.versions)

        ch_best_params_path_keyed = SIEVE_EMIT_BEST_PARAMS.out.best_params.map { meta, best_params_yaml ->
            tuple(meta.id, best_params_yaml)
        }
    } else {
        fromGrid = true
        def trainingGrid = buildTrainingGrid(
            resolveTrainingParams([:], params, gridSearchKeys()),
            params.grid_lr,
            params.grid_lambda_attr,
            params.grid_latent_dim,
            params.grid_hidden_dim,
            params.grid_num_attention_layers
        )

        ch_grid_train_input = channel
            .fromList(trainingGrid)
            .map { grid_params ->
                tuple(
                    cohortMeta.id,
                    [id: cohortMeta.id, run_id: grid_params.run_id, stage: 'grid', level: params.default_train_level],
                    grid_params,
                    params.default_train_level,
                    params.val_split
                )
            }
            .combine(ch_preprocessed_keyed, by: 0)
            .combine(ch_sex_map_keyed, by: 0)
            .combine(ch_pc_map_keyed, by: 0)
            .map { _key, meta, grid_params, level, val_split, preprocessed, sex_map, pc_map ->
                tuple(meta, preprocessed, sex_map, grid_params, level, val_split, [], pc_map)
            }

        SIEVE_TRAIN_SINGLE_GRID(ch_grid_train_input)
        ch_versions = ch_versions.mix(SIEVE_TRAIN_SINGLE_GRID.out.versions)
        ch_published_co2 = SIEVE_TRAIN_SINGLE_GRID.out.emissions.map { _meta, emissions -> emissions }

        SIEVE_SELECT_BEST_PARAMS(
            ch_selection_meta,
            SIEVE_TRAIN_SINGLE_GRID.out.selection_payload.map { _meta, run_dir -> run_dir }.collect()
        )
        ch_versions = ch_versions.mix(SIEVE_SELECT_BEST_PARAMS.out.versions)

        ch_best_params_path_keyed = SIEVE_SELECT_BEST_PARAMS.out.best_params.map { meta, best_params, _best_run_id, _summary ->
            tuple(meta.id, best_params)
        }
    }

    // In grid mode the selected run's values stand for the searched keys; a
    // launch value for those keys would replace what the search selected.
    def excludeLaunchKeys = fromGrid ? gridSearchKeys() : []
    ch_best_params_map_keyed = ch_best_params_path_keyed.map { cohort_id, best_params_path ->
        tuple(cohort_id, resolveTrainingParams(extractTrainingParams(best_params_path), params, excludeLaunchKeys))
    }

    emit:
    best_params_path_keyed = ch_best_params_path_keyed  // channel: [ val(cohort_id), path(best_params) ]
    best_params_map_keyed  = ch_best_params_map_keyed   // channel: [ val(cohort_id), val(resolved training params) ]
    published_co2          = ch_published_co2           // channel: path(emissions.csv) of the grid runs
    versions               = ch_versions                // channel: path(versions.yml)
    plot_sources           = ch_plot_sources            // channel: path(plot_files)
}
