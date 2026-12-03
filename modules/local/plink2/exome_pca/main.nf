// Exome ancestry PCA with PLINK2, step for step as applied to the revision
// cohorts: import, variant QC, sample QC, LD pruning, relatedness, PCA on the
// unrelated subset, projection of every sample. Thresholds come from task.ext
// (set from pca_* parameters in conf/modules.config).
process PLINK2_EXOME_PCA {
    tag "$meta.id"
    label 'process_medium'

    conda "${moduleDir}/environment.yml"
    container "${ workflow.containerEngine in ['singularity', 'apptainer'] && !task.ext.singularity_pull_docker_container ?
        'https://depot.galaxyproject.org/singularity/plink2:2.0.0a.6.9--h9948957_0' :
        'biocontainers/plink2:2.0.0a.6.9--h9948957_0' }"

    input:
    tuple val(meta), path(vcf), path(phenotypes)
    path lrld_regions
    val n_pcs

    output:
    tuple val(meta), path("*_projected.sscore"), emit: sscore
    tuple val(meta), path("*_pca.eigenval"), path("*_pca.eigenvec"), emit: pca
    tuple val(meta), path("*_missingness.smiss"), emit: missingness
    tuple val(meta), path("*_step4_king.king.cutoff.out.id"), emit: related
    tuple val(meta), path("*_samples_excluded_by_pca_qc.txt"), emit: excluded
    tuple val(meta), path("*_phenotypes_pca_qc.tsv"), emit: phenotypes
    tuple val(meta), path("*.log"), emit: logs
    path "versions.yml", emit: versions, topic: 'versions'

    when:
    task.ext.when == null || task.ext.when

    script:
    def prefix = task.ext.prefix ?: "${meta.id}"
    // Explicit null checks: a threshold of 0 is a valid choice and must not fall back to the default.
    def maf = task.ext.maf != null ? task.ext.maf : 0.05
    def geno = task.ext.geno != null ? task.ext.geno : 0.02
    def mind = task.ext.mind != null ? task.ext.mind : 0.05
    def r2 = task.ext.r2 != null ? task.ext.r2 : 0.2
    def excludeFailed = task.ext.exclude_failed ? 'true' : 'false'
    def mem = task.memory ? task.memory.toMega() : 16000
    def common = "--threads ${task.cpus} --memory ${mem}"
    // Last weight column of .eigenvec.allele: columns 1-5 are ID, alleles and count.
    def lastCol = 5 + (n_pcs as Integer)
    """
    n_psam() { awk 'NR>1' "\$1" | wc -l; }
    n_pvar() { grep -vc '^#' "\$1"; }

    # 1. Import: autosomes, biallelic ACGT SNVs, duplicate IDs removed.
    #    --double-id keeps IID equal to the VCF sample name used by sieve-preprocess.
    plink2 --vcf ${vcf} --double-id --allow-extra-chr --chr 1-22 \\
        --snps-only just-acgt --max-alleles 2 \\
        --set-all-var-ids '@:#:\$r:\$a' --new-id-max-allele-len 60 missing \\
        --rm-dup exclude-all ${common} --make-pgen --out ${prefix}_step1_raw
    n_raw=\$(n_psam ${prefix}_step1_raw.psam)

    # 2a. Variant QC before sample QC: per-sample missingness over all raw
    #     sites would remove most samples of a jointly called release.
    plink2 --pfile ${prefix}_step1_raw --geno ${geno} --maf ${maf} \\
        --hwe 1e-6 midp keep-fewhet --exclude bed1 ${lrld_regions} \\
        ${common} --make-pgen --out ${prefix}_step2a_variantqc
    n_var_qc=\$(n_pvar ${prefix}_step2a_variantqc.pvar)
    if [ "\$n_var_qc" -lt 5000 ]; then
        echo "ERROR: only \$n_var_qc variants survived variant QC; lower pca_maf or raise pca_geno." >&2
        exit 1
    fi

    # 2b. Sample QC over the QC'd variant set.
    plink2 --pfile ${prefix}_step2a_variantqc --mind ${mind} \\
        ${common} --make-pgen --out ${prefix}_step2_qc
    n_qc=\$(n_psam ${prefix}_step2_qc.psam)
    if [ "\$n_qc" -lt \$(( n_raw * 8 / 10 )) ]; then
        echo "ERROR: --mind ${mind} removed more than 20% of samples (\$n_raw -> \$n_qc)." >&2
        exit 1
    fi

    # Samples removed by --mind have no PCs. The analysis either stops, so that the
    # user decides, or leaves them out of the phenotype table read by preprocessing,
    # which removes them from the tensor and from everything derived from it.
    psam_ids() { awk 'NR==1 {for (i = 1; i <= NF; i++) if (\$i == "IID" || \$i == "#IID") c = i; next} {print \$c}' "\$1" | LC_ALL=C sort; }
    psam_ids ${prefix}_step2_qc.psam > kept_ids.txt
    psam_ids ${prefix}_step1_raw.psam | LC_ALL=C comm -23 - kept_ids.txt > ${prefix}_samples_excluded_by_pca_qc.txt
    n_excluded=\$(wc -l < ${prefix}_samples_excluded_by_pca_qc.txt)
    if [ "\$n_excluded" -gt 0 ] && [ "${excludeFailed}" != "true" ]; then
        echo "ERROR: --mind ${mind} removed \$n_excluded sample(s) from the PCA, so they have no PCs:" >&2
        head -n 20 ${prefix}_samples_excluded_by_pca_qc.txt >&2
        echo "Rerun with --pca_exclude_failed_samples to leave them out of the analysis, relax --pca_mind, or remove them upstream." >&2
        exit 1
    fi
    awk -F '\\t' 'NR==FNR {excluded[\$1]; next} !(\$1 in excluded)' \\
        ${prefix}_samples_excluded_by_pca_qc.txt ${phenotypes} > ${prefix}_phenotypes_pca_qc.tsv
    if [ "\$n_excluded" -gt 0 ]; then
        echo "WARNING: \$n_excluded sample(s) removed by --mind are left out of the analysis (--pca_exclude_failed_samples)." >&2
    fi

    # 3. LD pruning.
    plink2 --pfile ${prefix}_step2_qc --indep-pairwise 50 5 ${r2} \\
        ${common} --out ${prefix}_step3_prune
    n_pruned=\$(wc -l < ${prefix}_step3_prune.prune.in)
    if [ "\$n_pruned" -lt 20000 ]; then
        echo "WARNING: \$n_pruned pruned-in variants (fewer than 20,000); the PCs will be noisy." >&2
    fi

    # 4. Relatedness: second degree and closer are left out of the PCA fit.
    plink2 --pfile ${prefix}_step2_qc --extract ${prefix}_step3_prune.prune.in \\
        --king-cutoff 0.0884 ${common} --out ${prefix}_step4_king
    n_unrel=\$(wc -l < ${prefix}_step4_king.king.cutoff.in.id)

    # 5. PCA on the unrelated subset; exact up to 5000 samples, approx beyond.
    pca_mode=""
    if [ "\$n_unrel" -gt 5000 ]; then pca_mode="approx"; fi
    plink2 --pfile ${prefix}_step2_qc --extract ${prefix}_step3_prune.prune.in \\
        --keep ${prefix}_step4_king.king.cutoff.in.id --freq counts \\
        --pca ${n_pcs} \$pca_mode allele-wts ${common} --out ${prefix}_pca

    # 6. Project every sample, related ones included, onto the PCA axes.
    plink2 --pfile ${prefix}_step2_qc --extract ${prefix}_step3_prune.prune.in \\
        --read-freq ${prefix}_pca.acount \\
        --score ${prefix}_pca.eigenvec.allele 2 5 header-read no-mean-imputation variance-standardize \\
        --score-col-nums 6-${lastCol} ${common} --out ${prefix}_projected

    # 7. Per-sample missingness on the raw import, for technical-versus-ancestry checks.
    plink2 --pfile ${prefix}_step1_raw --missing sample-only ${common} --out ${prefix}_missingness

    rm -f ${prefix}_step1_raw.p* ${prefix}_step2a_variantqc.p* ${prefix}_step2_qc.p*

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        plink2: \$(plink2 --version 2>&1 | sed 's/^PLINK v//; s/ .*\$//')
    END_VERSIONS
    """

    stub:
    def prefix = task.ext.prefix ?: "${meta.id}"
    def header = (1..(n_pcs as Integer)).collect { i -> "PC${i}_AVG" }.join('\t')
    """
    printf '#FID\\tIID\\tALLELE_CT\\tNAMED_ALLELE_DOSAGE_SUM\\t${header}\\n' > ${prefix}_projected.sscore
    touch ${prefix}_pca.eigenval ${prefix}_pca.eigenvec ${prefix}_missingness.smiss
    touch ${prefix}_step4_king.king.cutoff.out.id ${prefix}_pca.log ${prefix}_samples_excluded_by_pca_qc.txt
    cp ${phenotypes} ${prefix}_phenotypes_pca_qc.tsv

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        plink2: 2.0.0a.6.9
    END_VERSIONS
    """
}
