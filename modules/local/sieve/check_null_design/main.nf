// Gate for a provided null tensor: null training starts only if it matches the
// real tensor and the run's PC design (see bin/check_null_design.py).
process SIEVE_CHECK_NULL_DESIGN {
    tag "$meta.id"
    label 'process_medium'

    conda "${moduleDir}/environment.yml"
    container "${(workflow.containerEngine in ['singularity', 'apptainer']) && !task.ext.singularity_pull_docker_container ? 'oras://ghcr.io/lescailab/sieve-container:561af3498b909967' : 'ghcr.io/lescailab/sieve-container:f7359bcae5deb8fc'}"

    input:
    tuple val(meta), path(real, stageAs: 'real/*'), path(null_data, stageAs: 'null/*'), path(pc_map), val(num_pcs)

    output:
    tuple val(meta), path('null_design_check.tsv'), emit: report
    path "versions.yml", emit: versions, topic: 'versions'

    when:
    task.ext.when == null || task.ext.when

    script:
    def designArgs = pc_map ? "--design pc --pc-map ${pc_map} --num-pcs ${num_pcs}" : '--design none'
    """
    check_null_design.py \\
        --real ${real} \\
        --null ${null_data} \\
        ${designArgs} \\
        --report null_design_check.tsv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        python: \$(python --version 2>&1 | sed 's/Python //')
    END_VERSIONS
    """

    stub:
    def designArgsStub = pc_map ? "--design pc --pc-map ${pc_map} --num-pcs ${num_pcs}" : '--design none'
    """
    # check_null_design.py options: ${designArgsStub}
    printf 'check\\trequired\\tfound\\tpass\\n' > null_design_check.tsv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        python: stub
    END_VERSIONS
    """
}
