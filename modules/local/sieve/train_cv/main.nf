process SIEVE_TRAIN_CV {
    tag "$meta.id:${meta.run_id ?: 'cv'}:${level}:cv${cv_folds}"
    label 'process_medium'
    label 'process_gpu'

    conda "${moduleDir}/environment.yml"
    container "${(workflow.containerEngine in ['singularity', 'apptainer']) && !task.ext.singularity_pull_docker_container ? 'oras://ghcr.io/lescailab/sieve-container:4e5ee912a61cbf6c' : 'ghcr.io/lescailab/sieve-container:1e0bcf9c7cb1e7c8'}"

    input:
    tuple val(meta), path(preprocessed), path(sex_map), val(train_params), val(level), val(cv_folds), path(pc_map)

    output:
    tuple val(meta), path('cv_output'), path('cv_results.yaml'), emit: cv_bundle
    tuple val(meta), path('cv_output/fold_*'), emit: fold_dirs
    tuple val(meta), path('*_emissions.csv'), optional: true, emit: emissions
    path "versions.yml", emit: versions, topic: 'versions'
    when:
    task.ext.when == null || task.ext.when

    script:
    def args = task.ext.args ?: ''
    // Same option builder as SIEVE_TRAIN_SINGLE, so both modes train with the
    // same resolved hyperparameters.
    def trainParamMap = train_params instanceof Map ? train_params : [:]
    def trainParamArgs = trainParamMap
        .findAll { key, value ->
            value != null && !(key.toString() in ['run_id', 'stage', 'level', 'annotation_level'])
        }
        .collect { key, value ->
            def cliKey = key.toString().replaceAll('_', '-')
            def cliValue = value instanceof String ? "\"${value}\"" : value.toString()
            "--${cliKey} ${cliValue}"
        }
        .join(' ')
    // PC covariates (PC-adjusted design); --num-pcs comes from train_params.
    def pcArgs = pc_map ? "--pc-map ${pc_map}" : ''
    """
    mkdir -p cv_output

    sieve-train \
        --preprocessed-data ${preprocessed} \
        --sex-map ${sex_map} \
        --output-dir cv_output \
        --experiment-name cv_run \
        --level ${level} \
        --cv ${cv_folds} \
        ${pcArgs} \
        ${trainParamArgs} \
        ${args}

    # sieve-train writes cv_output/cv_run/fold_<i>; the fold directories are
    # moved up one level, where SIEVE_SELECT_BEST_CHECKPOINT compares them.
    if ! compgen -G "cv_output/cv_run/fold_*" > /dev/null; then
        echo "ERROR: sieve-train wrote no fold directories under cv_output/cv_run" >&2
        exit 1
    fi
    mv cv_output/cv_run/fold_* cv_output/

    [[ -f cv_output/cv_run/cv_results.yaml ]] || { echo "ERROR: Missing cv_output/cv_run/cv_results.yaml" >&2; exit 1; }
    cp cv_output/cv_run/cv_results.yaml cv_results.yaml

    # CodeCarbon energy and emissions of the cross-validation run.
    if [[ -f cv_output/cv_run/co2footprint/emissions.csv ]]; then
        cp cv_output/cv_run/co2footprint/emissions.csv ${meta.run_id ?: 'cv'}_emissions.csv
    fi

    sieve_version=\$(sieve-train --version 2>/dev/null | head -n 1 || echo "unknown")

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        sieve: "\${sieve_version}"
END_VERSIONS
    """

    stub:
    def pcArgsStub = pc_map ? "--pc-map ${pc_map}" : ''
    def argsStub = task.ext.args ?: ''
    """
    # sieve-train extra options: ${argsStub}
    # sieve-train PC options: ${pcArgsStub}
    mkdir -p cv_output

    for i in \$(seq 1 ${cv_folds}); do
        fold_dir="cv_output/fold_\${i}"
        mkdir -p "\${fold_dir}"

        auc=\$(awk -v idx="\${i}" 'BEGIN{printf "%.4f", 0.78 + idx/200.0}')
        acc=\$(awk -v idx="\${i}" 'BEGIN{printf "%.4f", 0.68 + idx/250.0}')
        loss=\$(awk -v idx="\${i}" 'BEGIN{printf "%.4f", 0.52 - idx/250.0}')

        cat <<EOF_FOLD_INFO > "\${fold_dir}/fold_info.yaml"
metrics:
  auc: \${auc}
  accuracy: \${acc}
  loss: \${loss}
EOF_FOLD_INFO

        cat <<EOF_FOLD_CONFIG > "\${fold_dir}/config.yaml"
annotation_level: "${level}"
fold: \${i}
EOF_FOLD_CONFIG

        touch "\${fold_dir}/best_model.pt"
        printf 'history:\n  val_auc: [\${auc}]\n' > "\${fold_dir}/training_history.yaml"
    done

    cat <<EOF_CV_RESULTS > cv_results.yaml
n_folds: ${cv_folds}
metric_priority:
  - auc
  - accuracy
  - loss
EOF_CV_RESULTS

    touch ${meta.run_id ?: 'cv'}_emissions.csv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        sieve: "stub"
END_VERSIONS
    """
}
