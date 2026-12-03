//
// Subworkflow: Prepare all necessary files — sex map, preprocessed data, reference databases
//

include { SIEVE_INFER_SEX                                   } from '../../../modules/local/sieve/infer_sex/main'
include { SIEVE_EMIT_SEX_MAP                                } from '../../../modules/local/sieve/emit_sex_map/main'
include { SIEVE_PREPROCESS                                  } from '../../../modules/local/sieve/preprocess/main'
include { PLINK2_EXOME_PCA                                  } from '../../../modules/local/plink2/exome_pca/main'
include { SIEVE_PC_TABLE                                    } from '../../../modules/local/sieve/pc_table/main'
include { SIEVE_DOWNLOAD_REFERENCES                         } from '../../../modules/local/sieve/download_references/main'
include { resolveExecuteSteps; usesPcs } from '../../../lib/sieve_helpers'

workflow PREPROCESS {

    take:
    ch_selection_meta    // channel: val([id: cohort_id])

    main:

    ch_versions = channel.empty()
    ch_plot_sources = channel.empty()

    def cohortMeta = [id: params.cohort_id ?: 'cohort']

    def selectedSteps = resolveExecuteSteps(params.execute_step)

    def targetSex = selectedSteps.contains('sex')
    def targetPreprocess = selectedSteps.contains('preprocess')
    def targetGrid = selectedSteps.contains('grid')
    def targetCv = selectedSteps.contains('cv')
    def targetExplain = selectedSteps.contains('explain')
    def targetAblation = selectedSteps.contains('ablation')
    def targetNull = selectedSteps.contains('null')
    def targetEpistasis = selectedSteps.contains('epistasis')
    def targetValidation = selectedSteps.contains('validation')

    def useProvidedSexMap = params.sex_map as boolean
    def useProvidedPreprocessed = params.preprocessed_data as boolean
    def useProvidedBestCheckpoint = (params.best_checkpoint && params.checkpoint_config) as boolean

    def needExplain = targetExplain || targetEpistasis || targetValidation || targetNull || targetAblation
    def needBestCheckpoint = targetCv || needExplain
    def needBestParams = targetGrid || targetAblation || targetNull || (needBestCheckpoint && !useProvidedBestCheckpoint)
    def needPreprocessed = targetPreprocess || needBestParams || needExplain || (needBestCheckpoint && !useProvidedBestCheckpoint)
    def needSexMap = targetSex || needBestParams || needExplain || (needPreprocessed && !useProvidedPreprocessed)

    //
    // Sex map: infer or use provided
    //
    ch_effective_sex_map = channel.empty()

    if (needSexMap) {
        ch_resolved_sex_map = channel.empty()

        if (useProvidedSexMap) {
            ch_resolved_sex_map = channel.value(
                tuple(
                    cohortMeta,
                    file(params.sex_map, checkIfExists: true)
                )
            )
        } else {
            if (!params.infer_sex) {
                error('The selected steps require a sex map. Provide --sex_map or set --infer_sex true.')
            }

            ch_vcf_for_sex = channel
                .fromPath(params.vcf, checkIfExists: true)
                .map { vcf ->
                    def idx = file("${vcf}.tbi").exists() ? file("${vcf}.tbi") :
                              file("${vcf}.csi").exists() ? file("${vcf}.csi") :
                              []
                    def knownSex = params.known_sex ? file(params.known_sex, checkIfExists: true) : []
                    tuple(cohortMeta, vcf, idx, knownSex)
                }

            SIEVE_INFER_SEX(
                ch_vcf_for_sex,
                params.genome_build
            )
            ch_resolved_sex_map = SIEVE_INFER_SEX.out.sex_map
            ch_versions = ch_versions.mix(SIEVE_INFER_SEX.out.versions)
            ch_plot_sources = ch_plot_sources.mix(SIEVE_INFER_SEX.out.diagnostics.map { _meta, diagnostic -> diagnostic })
        }

        SIEVE_EMIT_SEX_MAP(ch_resolved_sex_map)
        ch_effective_sex_map = SIEVE_EMIT_SEX_MAP.out.sex_map
        ch_versions = ch_versions.mix(SIEVE_EMIT_SEX_MAP.out.versions)
    }

    //
    // PC table: computed from the VCF with PLINK2 (run_pca), given (pc_map), or
    // absent in the unadjusted design ([] keeps the channel shape for joins).
    //
    ch_pc_map = channel.empty()
    ch_pca_outputs = channel.empty()
    ch_pc_map_keyed = channel.value(tuple(cohortMeta.id, []))
    ch_pca_phenotypes = channel.empty()

    if (usesPcs(params) && needPreprocessed) {
        if (params.run_pca) {
            def lrldRegions = file(params.pca_lrld_file ?: "${projectDir}/assets/pca/long_range_ld_grch37.txt", checkIfExists: true)

            PLINK2_EXOME_PCA(
                channel.fromPath(params.vcf, checkIfExists: true)
                    .combine(channel.fromPath(params.phenotypes, checkIfExists: true))
                    .map { vcf, phenotypes -> tuple(cohortMeta, vcf, phenotypes) },
                lrldRegions,
                params.pca_n_pcs as Integer
            )
            ch_versions = ch_versions.mix(PLINK2_EXOME_PCA.out.versions)
            ch_pca_outputs = PLINK2_EXOME_PCA.out.pca.map { _meta, eigenval, eigenvec -> [eigenval, eigenvec] }
                .mix(PLINK2_EXOME_PCA.out.related.map { _meta, related -> related })
                .mix(PLINK2_EXOME_PCA.out.missingness.map { _meta, missingness -> missingness })
                .mix(PLINK2_EXOME_PCA.out.logs.map { _meta, logs -> logs })
                .mix(PLINK2_EXOME_PCA.out.excluded.map { _meta, excluded -> excluded })
            // Phenotypes without the samples removed by PCA sample QC (identical when none is removed).
            ch_pca_phenotypes = PLINK2_EXOME_PCA.out.phenotypes

            SIEVE_PC_TABLE(PLINK2_EXOME_PCA.out.sscore, params.num_pcs as Integer)
            ch_versions = ch_versions.mix(SIEVE_PC_TABLE.out.versions)
            ch_pc_map = SIEVE_PC_TABLE.out.pc_map
        } else {
            ch_pc_map = channel.value(tuple(cohortMeta, file(params.pc_map, checkIfExists: true)))
        }
        ch_pc_map_keyed = ch_pc_map.map { meta, pc_map -> tuple(meta.id, pc_map) }
    }

    //
    // Preprocess: run or use provided
    //
    ch_preprocessed = channel.empty()

    if (needPreprocessed) {
        if (useProvidedPreprocessed) {
            ch_preprocessed = channel.value(
                tuple(
                    cohortMeta,
                    file(params.preprocessed_data, checkIfExists: true)
                )
            )
        } else {
            ch_vcf_for_preprocess = channel
                .fromPath(params.vcf, checkIfExists: true)
                .map { vcf -> tuple(cohortMeta, vcf) }

            // With --run_pca the phenotype table comes from the PCA step, which stops the
            // run or leaves out the samples removed by its sample QC.
            ch_phenotypes = params.run_pca
                ? ch_pca_phenotypes
                : channel
                    .fromPath(params.phenotypes, checkIfExists: true)
                    .map { phenotypes -> tuple(cohortMeta, phenotypes) }

            ch_preprocess_input = ch_vcf_for_preprocess
                .combine(ch_phenotypes, by: 0)
                .combine(ch_effective_sex_map, by: 0)
                .map { meta, vcf, phenotypes, sex_map ->
                    tuple(meta, vcf, phenotypes, sex_map)
                }

            SIEVE_PREPROCESS(
                ch_preprocess_input,
                params.genome_build
            )
            ch_versions = ch_versions.mix(SIEVE_PREPROCESS.out.versions)
            ch_preprocessed = SIEVE_PREPROCESS.out.preprocessed
        }
    }

    ch_preprocessed_keyed = ch_preprocessed.map { meta, preprocessed ->
        tuple(meta.id, preprocessed)
    }

    ch_sex_map_keyed = ch_effective_sex_map.map { meta, sex_map ->
        tuple(meta.id, sex_map)
    }

    //
    // Download reference databases (for validation)
    //
    ch_ref_clinvar = channel.empty()
    ch_ref_gwas = channel.empty()
    ch_ref_go_mapping = channel.empty()

    if (targetValidation) {
        def hasProvidedRefs = params.clinvar_tsv || params.gwas_tsv || params.go_mapping_json
        def missingOptionalRefToken = '__SIEVE_OPTIONAL_REF_MISSING__'

        if (hasProvidedRefs) {
            ch_ref_clinvar     = params.clinvar_tsv     ? channel.value(file(params.clinvar_tsv, checkIfExists: true))     : channel.value(missingOptionalRefToken)
            ch_ref_gwas        = params.gwas_tsv        ? channel.value(file(params.gwas_tsv, checkIfExists: true))        : channel.value(missingOptionalRefToken)
            ch_ref_go_mapping  = params.go_mapping_json ? channel.value(file(params.go_mapping_json, checkIfExists: true)) : channel.value(missingOptionalRefToken)
        } else {
            SIEVE_DOWNLOAD_REFERENCES(
                ch_selection_meta,
                params.genome_build
            )
            ch_versions = ch_versions.mix(SIEVE_DOWNLOAD_REFERENCES.out.versions)

            ch_ref_clinvar    = SIEVE_DOWNLOAD_REFERENCES.out.references.map { _meta, clinvar, _gwas, _go -> clinvar }
            ch_ref_gwas       = SIEVE_DOWNLOAD_REFERENCES.out.references.map { _meta, _clinvar, gwas, _go -> gwas }
            ch_ref_go_mapping = SIEVE_DOWNLOAD_REFERENCES.out.references.map { _meta, _clinvar, _gwas, go -> go }
        }
    }

    emit:
    sex_map                = ch_effective_sex_map           // channel: [ val(meta), path(sex_map) ]
    preprocessed           = ch_preprocessed                // channel: [ val(meta), path(preprocessed) ]
    preprocessed_keyed     = ch_preprocessed_keyed          // channel: [ val(cohort_id), path(preprocessed) ]
    sex_map_keyed          = ch_sex_map_keyed               // channel: [ val(cohort_id), path(sex_map) ]
    pc_map                 = ch_pc_map                      // channel: [ val(meta), path(pc_map) ] (PC-adjusted design only)
    pca_outputs            = ch_pca_outputs                 // channel: PLINK2 eigenvalues, eigenvectors, related samples, missingness, logs
    pc_map_keyed           = ch_pc_map_keyed                // channel: [ val(cohort_id), path(pc_map) or [] ]
    ref_clinvar            = ch_ref_clinvar                  // channel: path(clinvar)
    ref_gwas               = ch_ref_gwas                     // channel: path(gwas)
    ref_go_mapping         = ch_ref_go_mapping               // channel: path(go_mapping)
    versions               = ch_versions                     // channel: path(versions.yml)
    plot_sources           = ch_plot_sources                  // channel: path(plot_files)
}
