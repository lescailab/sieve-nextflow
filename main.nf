#!/usr/bin/env nextflow
/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    lescailab/sieve
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    Github : https://github.com/lescailab/sieve-nextflow
    Website: https://nf-co.re/sieve
    Slack  : https://nfcore.slack.com/channels/sieve
----------------------------------------------------------------------------------------
*/

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    IMPORT FUNCTIONS / MODULES / SUBWORKFLOWS / WORKFLOWS
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

include { SIEVE } from './workflows/sieve'
include { PIPELINE_INITIALISATION } from './subworkflows/local/utils_nfcore_sieve_pipeline'
include { PIPELINE_COMPLETION } from './subworkflows/local/utils_nfcore_sieve_pipeline'

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    NAMED WORKFLOWS FOR PIPELINE
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

workflow NFCORE_SIEVE {

    main:

    SIEVE()

    emit:
    published         = SIEVE.out.published
    manifest          = SIEVE.out.manifest
    pipeline_versions = SIEVE.out.pipeline_versions
}

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    RUN MAIN WORKFLOW
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

workflow {

    main:

    //
    // Extract positional arguments from command line for nf-core template checks
    // In strict syntax mode, we parse workflow.commandLine to detect accidental positional args
    //
    def cmdLine = workflow.commandLine.toString()
    def tokens = cmdLine.tokenize(' ')
    def runIdx = tokens.indexOf('run')
    // Filter tokens: skip 'nextflow', 'run', the script name, flags/options, assignments,
    // and values that immediately follow a flag (option arguments).
    def optionValuePositions = [] as Set
    tokens.eachWithIndex { token, idx ->
        if (idx > runIdx + 1 && token.startsWith('-') && !token.contains('=')) {
            if (idx + 1 < tokens.size() && !tokens[idx + 1].startsWith('-')) {
                optionValuePositions << (idx + 1)
            }
        }
    }
    def cli_args = tokens.indexed().findAll { idx, token ->
        idx > runIdx + 1 && !token.startsWith('-') && !token.contains('=') && !(idx in optionValuePositions)
    }.collect { _idx, token -> token }

    PIPELINE_INITIALISATION(
        params.version,
        params.validate_params,
        params.monochrome_logs,
        cli_args,
        params.outdir,
        params.vcf,
        params.phenotypes,
        params.genome_build,
        params.infer_sex,
        params.known_sex,
        params.sex_map,
        params.preprocessed_data,
        params.best_params,
        params.best_checkpoint,
        params.checkpoint_config,
        params.execute_step,
        params.help,
        params.help_full,
        params.show_hidden
    )

    NFCORE_SIEVE()

    PIPELINE_COMPLETION(
        params.email,
        params.email_on_fail,
        params.plaintext_email,
        params.outdir,
        params.monochrome_logs,
        params.hook_url,
    )

    publish:
    results           = NFCORE_SIEVE.out.published
    manifest          = NFCORE_SIEVE.out.manifest
    pipeline_versions = NFCORE_SIEVE.out.pipeline_versions
}

//
// Published layout, per cohort under <outdir>/<cohort_id>/. Each item carries its own path
// (see docs/output.md): data/, ablation/<level>/, ablation/comparison_levels/,
// training_histories/<level>/, raw_attributions/<level>/, co2_consumption/<level>/,
// epistasis/L3/, validation/. pipeline_info/manifest.tsv lists every published file.
//
output {
    results           { path { _level, _model, rel, src -> src >> "${params.cohort_id}/${rel}" } }
    manifest          { path 'pipeline_info' }
    pipeline_versions { path 'pipeline_info' }
}

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    THE END
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/
