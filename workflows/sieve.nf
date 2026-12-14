/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    IMPORT MODULES / SUBWORKFLOWS / FUNCTIONS
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/
include { PREPROCESS        } from '../subworkflows/local/preprocess/main'
include { RESOLVE_TRAINING_PARAMS } from '../subworkflows/local/resolve_training_params/main'
include { TRAIN_AND_EXPLAIN } from '../subworkflows/local/train_and_explain/main'
include { ABLATION          } from '../subworkflows/local/ablation/main'
include { EPISTASIS         } from '../subworkflows/local/epistasis/main'
include { VALIDATION        } from '../subworkflows/local/validation/main'
include { resolveExecuteSteps; softwareVersionsToYAML; retargetLevel; manifestHeader; manifestRows } from '../lib/sieve_helpers'

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    RUN MAIN WORKFLOW
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

workflow SIEVE {

    main:

    ch_versions = channel.empty()
    ch_plot_sources = channel.empty()

    def cohortMeta = [id: params.cohort_id ?: 'cohort']
    def ch_selection_meta = channel.value([id: cohortMeta.id])

    def selectedSteps = resolveExecuteSteps(params.execute_step)
    log.info("Executing SIEVE steps: ${selectedSteps.join(', ')}")

    def targetExplain = selectedSteps.contains('explain')
    def targetAblation = selectedSteps.contains('ablation')
    def targetNull = selectedSteps.contains('null')
    def targetEpistasis = selectedSteps.contains('epistasis')
    def targetValidation = selectedSteps.contains('validation')
    def targetPlots = selectedSteps.contains('plots')

    def needExplain = targetExplain || targetEpistasis || targetValidation || targetNull
    def needBestCheckpoint = selectedSteps.contains('cv') || needExplain
    def useProvidedBestCheckpoint = (params.best_checkpoint && params.checkpoint_config) as boolean
    def needBestParams = selectedSteps.contains('grid') || targetAblation || targetNull || (needBestCheckpoint && !useProvidedBestCheckpoint)

    //
    // SUBWORKFLOW: Preprocess — sex map, preprocessed data, grid search, best params, reference databases
    //
    PREPROCESS(ch_selection_meta)
    ch_versions = ch_versions.mix(PREPROCESS.out.versions)
    ch_plot_sources = ch_plot_sources.mix(PREPROCESS.out.plot_sources)

    //
    // SUBWORKFLOW: Training hyperparameters — provided file, fixed values or grid search
    //
    ch_best_params_map_keyed = channel.empty()
    // Every published item: [level, model, path under the cohort folder, source file or directory]
    ch_published = channel.empty()

    if (needBestParams) {
        RESOLVE_TRAINING_PARAMS(
            ch_selection_meta,
            PREPROCESS.out.preprocessed_keyed,
            PREPROCESS.out.sex_map_keyed,
            PREPROCESS.out.pc_map_keyed
        )
        ch_versions = ch_versions.mix(RESOLVE_TRAINING_PARAMS.out.versions)
        ch_plot_sources = ch_plot_sources.mix(RESOLVE_TRAINING_PARAMS.out.plot_sources)
        ch_published = ch_published.mix(
            RESOLVE_TRAINING_PARAMS.out.published_co2.map { emissions -> tuple('-', '-', "co2_consumption/grid_search/${emissions.name}", emissions) }
        )
        ch_best_params_map_keyed = RESOLVE_TRAINING_PARAMS.out.best_params_map_keyed
    }

    //
    // SUBWORKFLOW: Train and explain — CV training, best checkpoint, explainability, null baseline comparison
    //
    ch_real_rankings = channel.empty()
    ch_null_attributions_npz = channel.value([])
    ch_null_variant_rankings = channel.value([])
    ch_best_checkpoint_keyed = channel.empty()
    ch_null_preprocessed_keyed = channel.empty()
    ch_best_fold_info_keyed = channel.empty()
    ch_main_selection_payload = channel.empty()
    ch_main_corrected = channel.empty()
    ch_main_calibrated = channel.empty()

    if (needBestCheckpoint || needExplain || targetNull || targetAblation) {
        TRAIN_AND_EXPLAIN(
            ch_selection_meta,
            PREPROCESS.out.preprocessed_keyed,
            PREPROCESS.out.sex_map_keyed,
            ch_best_params_map_keyed,
            PREPROCESS.out.pc_map_keyed
        )
        ch_versions = ch_versions.mix(TRAIN_AND_EXPLAIN.out.versions)
        ch_plot_sources = ch_plot_sources.mix(TRAIN_AND_EXPLAIN.out.plot_sources)
        ch_published = ch_published.mix(TRAIN_AND_EXPLAIN.out.published)
        ch_real_rankings = TRAIN_AND_EXPLAIN.out.real_rankings
        ch_null_attributions_npz = TRAIN_AND_EXPLAIN.out.null_attributions_npz
        ch_null_variant_rankings = TRAIN_AND_EXPLAIN.out.null_variant_rankings
        ch_best_checkpoint_keyed = TRAIN_AND_EXPLAIN.out.best_checkpoint_keyed
        ch_null_preprocessed_keyed = TRAIN_AND_EXPLAIN.out.null_preprocessed_keyed
        ch_best_fold_info_keyed = TRAIN_AND_EXPLAIN.out.best_fold_info_keyed
        ch_main_selection_payload = TRAIN_AND_EXPLAIN.out.main_selection_payload
        ch_main_corrected = TRAIN_AND_EXPLAIN.out.main_corrected
        ch_main_calibrated = TRAIN_AND_EXPLAIN.out.main_calibrated
    }

    //
    // SUBWORKFLOW: Ablation — train per-level models, explain, per-level null comparison, gene lists, compare
    //
    if (targetAblation) {
        // A fold partition exists only when cross-validation runs in this pipeline run: the condition of nullUsesFoldSplit
        // in TRAIN_AND_EXPLAIN, plus needBestCheckpoint, because a run with ablation alone trains no CV models.
        def runSingleTrainingForMain = (params.cv_folds as Integer ?: 5) <= 1
        def ablationUsesFoldSplit = params.ablation_use_best_fold_split && needBestCheckpoint && !useProvidedBestCheckpoint && !runSingleTrainingForMain
        if (params.ablation_use_best_fold_split && !ablationUsesFoldSplit) {
            log.warn('ablation_use_best_fold_split is set, but this run has no cross-validation fold to take the partition from; the ablation models use a random split with val_split instead.')
        }
        def ch_ablation_split_keyed = ablationUsesFoldSplit ? ch_best_fold_info_keyed : channel.value(tuple(cohortMeta.id, []))

        // When this run trains the main model and its null, the ablation takes default_train_level
        // from the main analysis (the best CV fold, or the single training when cv_folds <= 1)
        // instead of training that level again. Reuse requires the main real and null models to
        // share the partition of the other ablation levels: with cross-validation, all of them
        // take the best fold's partition; with cv_folds <= 1, all of them draw the same split
        // from val_split and the seed. A supplied checkpoint carries no training metrics. In the
        // other cases the ablation trains the level itself.
        def mainNullUsesFoldSplit = params.null_use_best_fold_split && !useProvidedBestCheckpoint && !runSingleTrainingForMain
        def partitionsMatch = runSingleTrainingForMain || (ablationUsesFoldSplit && mainNullUsesFoldSplit)
        def reuseMainLevel = targetNull && !useProvidedBestCheckpoint && partitionsMatch

        ABLATION(
            ch_selection_meta,
            PREPROCESS.out.preprocessed_keyed,
            PREPROCESS.out.sex_map_keyed,
            ch_best_params_map_keyed,
            ch_null_preprocessed_keyed,
            PREPROCESS.out.pc_map_keyed,
            ch_ablation_split_keyed,
            reuseMainLevel,
            ch_main_selection_payload,
            ch_main_corrected,
            ch_main_calibrated
        )
        ch_versions = ch_versions.mix(ABLATION.out.versions)
        ch_plot_sources = ch_plot_sources.mix(ABLATION.out.plot_sources)

        // When the ablation trains default_train_level itself while the main analysis also runs,
        // its outputs at that level are published as level retrained_<level>, beside the main
        // analysis's: ablation/retrained_<level>/, raw_attributions/retrained_<level>/, and so on.
        def separateMainLevel = !reuseMainLevel && (needBestCheckpoint || targetNull)
        def retrainedLevel = "retrained_${params.default_train_level}"
        ch_published = ch_published.mix(
            ABLATION.out.published.map { level, model, rel, src ->
                separateMainLevel && level == params.default_train_level
                    ? tuple(retrainedLevel, model, retargetLevel(rel, retrainedLevel), src)
                    : tuple(level, model, rel, src)
            }
        )
    }

    //
    // SUBWORKFLOW: Epistasis — audit co-occurrence, validate, power analysis, gene interactions
    //
    if (targetEpistasis) {
        EPISTASIS(
            PREPROCESS.out.preprocessed,
            PREPROCESS.out.preprocessed_keyed,
            ch_real_rankings,
            ch_best_checkpoint_keyed,
            ch_null_attributions_npz,
            ch_null_variant_rankings
        )
        ch_versions = ch_versions.mix(EPISTASIS.out.versions)
        ch_plot_sources = ch_plot_sources.mix(EPISTASIS.out.plot_sources)
        // Each item is a group of files; a group goes to epistasis_audit/ when its paths mention
        // 'epistasis', to gene_interactions/ when they mention 'gene_interaction'.
        ch_published = ch_published
            .mix(EPISTASIS.out.published_explainability_analysis.filter { item -> item.toString().contains('epistasis') }
                .flatMap { item -> [item].flatten().collect { f -> tuple('L3', 'real', "epistasis/L3/epistasis_audit/${f.name}", f) } })
            .mix(EPISTASIS.out.published_explainability_analysis.filter { item -> item.toString().contains('gene_interaction') }
                .flatMap { item -> [item].flatten().collect { f -> tuple('L3', 'real', "epistasis/L3/gene_interactions/${f.name}", f) } })
    }

    //
    // SUBWORKFLOW: Validation — validate discoveries and collect plots
    //
    if (targetValidation || targetPlots) {
        VALIDATION(
            ch_selection_meta,
            ch_real_rankings,
            PREPROCESS.out.ref_clinvar,
            PREPROCESS.out.ref_gwas,
            PREPROCESS.out.ref_go_mapping,
            ch_plot_sources
        )
        ch_versions = ch_versions.mix(VALIDATION.out.versions)
        ch_published = ch_published.mix(
            VALIDATION.out.published_explainability_analysis
                .mix(VALIDATION.out.published_plots)
                .flatten()
                .map { f -> tuple('-', '-', "validation/${f.name}", f) }
        )
    }

    softwareVersionsToYAML(ch_versions)
        .collectFile(
            name: 'nf_core_sieve_software_versions.yml',
            sort: true,
            newLine: true
        )
        .set { ch_collated_versions }

    ch_published = ch_published
        .mix(PREPROCESS.out.sex_map.map { _meta, sex_map_file -> tuple('-', '-', "data/${sex_map_file.name}", sex_map_file) })
        .mix(PREPROCESS.out.preprocessed.map { _meta, preprocessed_file -> tuple('-', '-', "data/${preprocessed_file.name}", preprocessed_file) })
        .mix(PREPROCESS.out.pc_map.map { _meta, pc_map_file -> tuple('-', '-', "data/${pc_map_file.name}", pc_map_file) })
        .mix(PREPROCESS.out.pca_outputs.flatten().map { f -> tuple('-', '-', "data/pca/${f.name}", f) })

    // Only task outputs are published: a file supplied by the user (a checkpoint, a PC table)
    // lies outside the work directory and is not copied to the results.
    def workDirPath = workflow.workDir
    ch_published = ch_published.filter { _level, _model, _rel, src ->
        src.toUriString().startsWith(workDirPath.toUriString() + '/')
    }

    // pipeline_info/manifest.tsv: one row per published file, with the task that wrote it
    def cohortId = cohortMeta.id
    ch_manifest = ch_published
        .flatMap { level, model, rel, src ->
            manifestRows(cohortId, level, model, "${cohortId}/${rel}", src, workDirPath)
        }
        .collectFile(
            name: 'manifest.tsv',
            seed: manifestHeader(),
            newLine: true,
            sort: { row -> row.tokenize('\t')[3] }
        )

    emit:
    published         = ch_published         // channel: [ val(level), val(model), val(path under the cohort folder), path(file or dir) ]
    manifest          = ch_manifest          // channel: path(manifest.tsv)
    pipeline_versions = ch_collated_versions
    versions          = ch_versions
}

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    THE END
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/
