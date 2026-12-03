// PC table for --pc-map from the PLINK2 projection (see bin/make_pc_table.py).
process SIEVE_PC_TABLE {
    tag "$meta.id"
    label 'process_single'

    conda "${moduleDir}/environment.yml"
    container "${(workflow.containerEngine in ['singularity', 'apptainer']) && !task.ext.singularity_pull_docker_container ? 'oras://ghcr.io/lescailab/sieve-container:e8927b0fa4e8ff4f' : 'ghcr.io/lescailab/sieve-container:e8927b0fa4e8ff4f'}"

    input:
    tuple val(meta), path(sscore)
    val num_pcs

    output:
    tuple val(meta), path('*_pc_map.tsv'), emit: pc_map
    path "versions.yml", emit: versions, topic: 'versions'

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    """
    make_pc_table.py \\
        --sscore ${sscore} \\
        --num-pcs ${num_pcs} \\
        --output ${prefix}_pc_map.tsv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        python: \$(python --version 2>&1 | sed 's/Python //')
        pandas: \$(python -c 'import pandas; print(pandas.__version__)')
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def header = (['sample_id'] + (1..(num_pcs as Integer)).collect { i -> "PC${i}" }).join('\t')
    """
    printf '${header}\\n' > ${prefix}_pc_map.tsv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        python: stub
    END_VERSIONS
    """
}
