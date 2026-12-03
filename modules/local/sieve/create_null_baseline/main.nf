process SIEVE_CREATE_NULL_BASELINE {
    tag "$meta.id:${meta.run_id ?: 'null_baseline'}"
    label 'process_medium'

    conda "${moduleDir}/environment.yml"
    container "${(workflow.containerEngine in ['singularity', 'apptainer']) && !task.ext.singularity_pull_docker_container ? 'oras://ghcr.io/lescailab/sieve-container:e8927b0fa4e8ff4f' : 'ghcr.io/lescailab/sieve-container:e8927b0fa4e8ff4f'}"

    input:
    tuple val(meta), path(preprocessed), val(seed), path(pc_map), val(num_pcs), val(n_strata)

    output:
    tuple val(meta), path('preprocessed_NULL.pt'), emit: null_preprocessed
    tuple val(meta), path('null_creation.log'), emit: creation_log
    path "versions.yml", emit: versions, topic: 'versions'
    when:
    task.ext.when == null || task.ext.when

    script:
    def args = task.ext.args ?: ''
    // PC-adjusted design: permute labels within strata of PC-based case propensity.
    def stratifyArgs = pc_map ? "--stratify-pc-map ${pc_map} --stratify-num-pcs ${num_pcs} --n-strata ${n_strata}" : ''
    """
    sieve-create-null-baseline \
        --input ${preprocessed} \
        --output preprocessed_NULL.pt \
        --seed ${seed} \
        ${stratifyArgs} \
        ${args} > null_creation.log 2>&1 || { cat null_creation.log >&2; exit 1; }

    # The log holds the per-stratum table and the propensity AUCs of the original
    # and permuted labels (stratified null).
    cat null_creation.log

    [[ -f preprocessed_NULL.pt ]] || { echo "ERROR: create_null_baseline did not produce preprocessed_NULL.pt" >&2; exit 1; }

    sieve_version=\$(sieve-create-null-baseline --version 2>/dev/null | head -n 1 || echo "unknown")

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        sieve: "\${sieve_version}"
END_VERSIONS
    """

    stub:
    def stratifyArgsStub = pc_map ? "--stratify-pc-map ${pc_map} --stratify-num-pcs ${num_pcs} --n-strata ${n_strata}" : ''
    """
    # sieve-create-null-baseline stratification options: ${stratifyArgsStub}
    touch preprocessed_NULL.pt null_creation.log

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        sieve: "stub"
END_VERSIONS
    """
}
