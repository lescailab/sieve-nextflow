/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    Local helper functions for the SIEVE pipeline
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

def splitCsvValues(value) {
    if (value == null) {
        return []
    }
    if (value instanceof java.util.List) {
        return value
    }
    return value
        .toString()
        .split(',')
        .collect { entry -> entry.trim() }
        .findAll { entry -> entry }
}

def executionStepNames() {
    return [
        'sex',
        'preprocess',
        'grid',
        'cv',
        'explain',
        'ablation',
        'null',
        'epistasis',
        'validation',
        'plots',
    ] as java.util.LinkedHashSet
}

def normalizeExecutionStep(rawStep) {
    if (rawStep == null) {
        return null
    }

    def step = rawStep
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(/[\s-]+/, '_')

    def aliases = [
        all: 'all',
        sex: 'sex',
        sex_map: 'sex',
        infer_sex: 'sex',
        preprocess: 'preprocess',
        preprocessing: 'preprocess',
        preprocessed: 'preprocess',
        grid: 'grid',
        grid_search: 'grid',
        best_params: 'grid',
        hyperparameter_search: 'grid',
        cv: 'cv',
        cross_fold: 'cv',
        cross_validation: 'cv',
        checkpoint_selection: 'cv',
        explain: 'explain',
        explainability: 'explain',
        ablation: 'ablation',
        ablation_experiment: 'ablation',
        null: 'null',
        null_model: 'null',
        null_baseline: 'null',
        epistasis: 'epistasis',
        epistasis_validation: 'epistasis',
        validation: 'validation',
        discoveries: 'validation',
        discovery_validation: 'validation',
        plots: 'plots',
        collect_plots: 'plots',
    ]

    return aliases.containsKey(step) ? aliases[step] : step
}

def resolveExecuteSteps(stepValue) {
    def allSteps = executionStepNames()
    def requested = splitCsvValues(stepValue)
        .collect { entry -> normalizeExecutionStep(entry) }
        .findAll { entry -> entry }

    if (!requested) {
        return allSteps
    }

    if (requested.contains('all')) {
        return allSteps
    }

    def invalid = requested.findAll { entry -> !(entry in allSteps) }.unique()
    if (invalid) {
        throw new IllegalArgumentException("Invalid --execute_step value(s): ${invalid.join(', ')}. Allowed values: ${allSteps.join(', ')}")
    }

    return requested as java.util.LinkedHashSet
}

def asNioPath(pathLike) {
    if (pathLike instanceof java.nio.file.Path) {
        return pathLike
    }
    return nextflow.file.FileHelper.asPath(pathLike.toString())
}

def pathExists(pathLike) {
    if (!pathLike) {
        return false
    }
    try {
        return java.nio.file.Files.exists(asNioPath(pathLike))
    } catch (Exception _ignored) {
        return false
    }
}

def assertExistingFile(pathLike, paramName, failFn) {
    if (!pathExists(pathLike)) {
        failFn.call("The file provided to ${paramName} does not exist: ${pathLike}")
    }
}

def validateSieveArguments(
    vcf,
    phenotypes,
    genomeBuild,
    inferSex,
    knownSex,
    sexMap,
    preprocessedData,
    bestParams,
    bestCheckpoint,
    checkpointConfig,
    executeStep,
    cvFolds,
    pipelineParams,
    logHandle,
    errorFn
) {
    def fail = errorFn ?: { message -> throw new IllegalArgumentException(message) }

    def selectedSteps = resolveExecuteSteps(executeStep)

    // Fixed-training-params: all-or-none.
    validateFixedTrainingParams(pipelineParams, fail)

    validatePcDesign(pipelineParams, vcf, preprocessedData, sexMap, genomeBuild, selectedSteps, logHandle, fail)

    // CV folds: <=1 means single-training mode.
    if (cvFolds != null) {
        def foldsInt
        try {
            foldsInt = cvFolds as Integer
        } catch (Exception _ignored) {
            fail.call("Parameter --cv_folds must be an integer, got: ${cvFolds}")
            return
        }
        if (foldsInt < 0) {
            fail.call("Parameter --cv_folds must be >= 0, got: ${foldsInt}")
        } else if (foldsInt <= 1) {
            logHandle?.warn("--cv_folds=${foldsInt}: cross-validation is skipped; a single training pass will run with --val_split=${pipelineParams?.val_split}.")
        }
    }

    // Classifier type: enum check (null = use upstream default).
    if (pipelineParams?.train_classifier_type != null) {
        def allowedClassifierTypes = ['flatten', 'attention_pool']
        if (!(pipelineParams.train_classifier_type in allowedClassifierTypes)) {
            fail.call("Invalid --train_classifier_type '${pipelineParams.train_classifier_type}'. Allowed values: ${allowedClassifierTypes.join(', ')}")
        }
    }

    // Hyperparameter sources: a provided checkpoint is used as the main model; a
    // --best_params file replaces the grid search; values given at launch
    // override the file in every model the run trains.
    if (bestCheckpoint && (bestParams || hasFixedTrainingParams(pipelineParams))) {
        logHandle?.warn('--best_checkpoint is used as the main model; --best_params and --train_* values apply only to the models this run trains (null, ablation).')
    } else if (bestParams && hasFixedTrainingParams(pipelineParams)) {
        logHandle?.warn('--train_lr/--train_lambda_attr/--train_latent_dim given at launch override the values in --best_params.')
    }

    def targetSex = selectedSteps.contains('sex')
    def targetPreprocess = selectedSteps.contains('preprocess')
    def targetGrid = selectedSteps.contains('grid')
    def targetCv = selectedSteps.contains('cv')
    def targetExplain = selectedSteps.contains('explain')
    def targetAblation = selectedSteps.contains('ablation')
    def targetNull = selectedSteps.contains('null')
    def targetEpistasis = selectedSteps.contains('epistasis')
    def targetValidation = selectedSteps.contains('validation')

    def useProvidedPreprocessed = preprocessedData as boolean
    def useProvidedBestCheckpoint = (bestCheckpoint && checkpointConfig) as boolean

    def needExplain = targetExplain || targetEpistasis || targetValidation || targetNull
    def needBestCheckpoint = targetCv || needExplain
    def needBestParams = targetGrid || targetAblation || targetNull || (needBestCheckpoint && !useProvidedBestCheckpoint)
    def needPreprocessed = targetPreprocess || needBestParams || needExplain || (needBestCheckpoint && !useProvidedBestCheckpoint)
    def needSexMap = targetSex || needBestParams || (needPreprocessed && !useProvidedPreprocessed)

    if ((bestCheckpoint && !checkpointConfig) || (!bestCheckpoint && checkpointConfig)) {
        fail.call('Parameters --best_checkpoint and --checkpoint_config must be provided together.')
    }

    if (bestCheckpoint) {
        assertExistingFile(bestCheckpoint, '--best_checkpoint', fail)
        if (!bestCheckpoint.toString().endsWith('.pt')) {
            fail.call('The --best_checkpoint input should be a .pt file.')
        }
    }

    if (checkpointConfig) {
        assertExistingFile(checkpointConfig, '--checkpoint_config', fail)
        if (!(checkpointConfig.toString().endsWith('.yaml') || checkpointConfig.toString().endsWith('.yml'))) {
            fail.call('The --checkpoint_config input should end with .yaml or .yml.')
        }
    }

    if (bestParams) {
        assertExistingFile(bestParams, '--best_params', fail)
        if (!(bestParams.toString().endsWith('.yaml') || bestParams.toString().endsWith('.yml'))) {
            fail.call('The --best_params input should end with .yaml or .yml.')
        }
    }

    if (preprocessedData) {
        assertExistingFile(preprocessedData, '--preprocessed_data', fail)
        if (!preprocessedData.toString().endsWith('.pt')) {
            fail.call('The --preprocessed_data input must end with .pt')
        }
    }

    if (knownSex) {
        assertExistingFile(knownSex, '--known_sex', fail)
    }

    if (sexMap) {
        assertExistingFile(sexMap, '--sex_map', fail)
        if (inferSex) {
            logHandle?.warn('Both --sex_map and --infer_sex were provided. The pipeline will use --sex_map and skip sex inference.')
        }
    }

    def needsRawVcfForSex = needSexMap && !sexMap
    def needsRawVcfForPreprocess = needPreprocessed && !useProvidedPreprocessed
    def needsRawVcf = needsRawVcfForSex || needsRawVcfForPreprocess
    def needsPhenotypes = needPreprocessed && !useProvidedPreprocessed

    if (needSexMap && !sexMap && !inferSex) {
        fail.call('The selected execution steps require sex information. Provide --sex_map or set --infer_sex true.')
    }

    def willRunSexInference = needSexMap && !sexMap && inferSex
    if (knownSex && !willRunSexInference) {
        logHandle?.warn('Parameter --known_sex is only used when the pipeline runs sex inference. It will be ignored for the current inputs and selected steps.')
    }

    if (needsRawVcf) {
        if (!vcf) {
            fail.call('Missing required argument: --vcf (required by selected execution steps).')
        }

        if (!pathExists(vcf)) {
            fail.call("The file provided to --vcf does not exist: ${vcf}")
        }

        if (!vcf.toString().endsWith('.vcf.gz')) {
            fail.call('The --vcf input must end with .vcf.gz')
        }

        def tbiIndex = "${vcf}.tbi"
        def csiIndex = "${vcf}.csi"
        if (!pathExists(tbiIndex) && !pathExists(csiIndex)) {
            fail.call("Could not find a VCF index for '${vcf}'. Expected '${vcf}.tbi' or '${vcf}.csi'.")
        }
    }

    if (needsPhenotypes) {
        if (!phenotypes) {
            fail.call('Missing required argument: --phenotypes (required when preprocessing runs).')
        }

        if (!pathExists(phenotypes)) {
            fail.call("The file provided to --phenotypes does not exist: ${phenotypes}")
        }
    }

    if (needsRawVcf) {
        def allowedBuilds = ['GRCh37', 'GRCh38']
        if (!(genomeBuild in allowedBuilds)) {
            fail.call("Invalid --genome_build '${genomeBuild}'. Supported values: ${allowedBuilds.join(', ')}")
        }
    }
}

// The run is PC-adjusted when PCs are computed (run_pca) or given (pc_map):
// PCs are then covariates of every model and the null is permuted within
// PC-propensity strata. Otherwise no step uses PCs and the null is unrestricted.
def usesPcs(pipelineParams) {
    return (pipelineParams.run_pca || pipelineParams.pc_map) as boolean
}

def effectiveNumPcs(pipelineParams) {
    return usesPcs(pipelineParams) ? (pipelineParams.num_pcs as Integer) : 0
}

def validatePcDesign(pipelineParams, vcf, preprocessedData, sexMap, genomeBuild, selectedSteps, logHandle, failFn) {
    def p = pipelineParams
    def fail = failFn ?: { message -> throw new IllegalArgumentException(message) }

    if (p.run_pca && p.pc_map) {
        fail.call('--run_pca and --pc_map are alternatives: give --pc_map with --run_pca false to use a PC table already computed, or leave --pc_map unset to compute it from --vcf.')
    }

    if (usesPcs(p)) {
        def numPcs = p.num_pcs != null ? (p.num_pcs as Integer) : 0
        if (numPcs <= 0) {
            fail.call("The run is PC-adjusted (--run_pca or --pc_map) and needs --num_pcs > 0, got ${p.num_pcs}.")
        }
        if (p.run_pca) {
            if (!vcf) {
                fail.call('--run_pca computes the PCs from --vcf with PLINK2 and cannot use a tensor. For a run starting from --preprocessed_data, give --pc_map with the PC table and --run_pca false.')
            }
            if (numPcs > (p.pca_n_pcs as Integer)) {
                fail.call("--num_pcs ${numPcs} exceeds --pca_n_pcs ${p.pca_n_pcs}, the number of PCs computed.")
            }
            if (p.pca_lrld_file) {
                assertExistingFile(p.pca_lrld_file, '--pca_lrld_file', fail)
            } else if (genomeBuild != 'GRCh37') {
                fail.call("The built-in long-range LD regions are GRCh37 coordinates. For --genome_build ${genomeBuild}, give --pca_lrld_file with regions in that build (bed1: chromosome, start, end, name).")
            }
        }
        if (p.pc_map) {
            assertExistingFile(p.pc_map, '--pc_map', fail)
        }
    } else if (p.num_pcs != null && (p.num_pcs as Integer) > 0) {
        logHandle?.info("Unadjusted design (--run_pca false, no --pc_map): no PC covariates; --num_pcs ${p.num_pcs} is not used.")
    }

    if (p.null_data) {
        assertExistingFile(p.null_data, '--null_data', fail)
        if (!p.null_data.toString().endsWith('.pt')) {
            fail.call('The --null_data input must end with .pt')
        }
        if (p.run_pca) {
            fail.call('A provided --null_data must be checked against the PC table it was stratified on: give that table with --pc_map and --run_pca false.')
        }
    }

    if (p.null_n_strata == null || (p.null_n_strata as Integer) < 2) {
        fail.call("--null_n_strata must be at least 2, got ${p.null_n_strata}.")
    }

    def needsModels = ['grid', 'cv', 'explain', 'null', 'ablation', 'epistasis', 'validation'].any { step -> step in selectedSteps }
    if (preprocessedData && !vcf && !sexMap && needsModels) {
        fail.call('A run starting from --preprocessed_data without --vcf needs --sex_map: sex inference reads the VCF.')
    }
}

def hasFixedTrainingParams(pipelineParams) {
    if (pipelineParams == null) {
        return false
    }
    def lr = pipelineParams.train_lr
    def lambdaAttr = pipelineParams.train_lambda_attr
    def latentDim = pipelineParams.train_latent_dim
    return (lr != null) && (lambdaAttr != null) && (latentDim != null)
}

def validateFixedTrainingParams(pipelineParams, failFn) {
    def fail = failFn ?: { message -> throw new IllegalArgumentException(message) }
    if (pipelineParams == null) {
        return
    }
    def lr = pipelineParams.train_lr
    def lambdaAttr = pipelineParams.train_lambda_attr
    def latentDim = pipelineParams.train_latent_dim
    def provided = []
    def missing = []
    if (lr != null) { provided << '--train_lr' } else { missing << '--train_lr' }
    if (lambdaAttr != null) { provided << '--train_lambda_attr' } else { missing << '--train_lambda_attr' }
    if (latentDim != null) { provided << '--train_latent_dim' } else { missing << '--train_latent_dim' }
    if (provided && missing) {
        fail.call("Fixed training hyperparameters must be supplied all together. Provided: ${provided.join(', ')}. Missing: ${missing.join(', ')}.")
    }
}

def buildFixedTrainingParams(baseTrainParams, pipelineParams) {
    def runParams = new java.util.LinkedHashMap(baseTrainParams ?: [:])
    runParams.put('run_id', 'fixed')
    if (pipelineParams.train_lr != null)              { runParams.put('lr', pipelineParams.train_lr as Double) }
    if (pipelineParams.train_lambda_attr != null)     { runParams.put('lambda_attr', pipelineParams.train_lambda_attr as Double) }
    if (pipelineParams.train_latent_dim != null)      { runParams.put('latent_dim', pipelineParams.train_latent_dim as Integer) }
    if (pipelineParams.train_hidden_dim != null)      { runParams.put('hidden_dim', pipelineParams.train_hidden_dim as Integer) }
    if (pipelineParams.train_num_attention_layers != null) { runParams.put('num_attention_layers', pipelineParams.train_num_attention_layers as Integer) }
    if (pipelineParams.train_num_heads != null)       { runParams.put('num_heads', pipelineParams.train_num_heads as Integer) }
    if (pipelineParams.train_classifier_type != null) { runParams.put('classifier_type', pipelineParams.train_classifier_type as String) }
    return runParams
}

def renderParamsAsYaml(paramsMap) {
    def yaml = new org.yaml.snakeyaml.Yaml()
    def serializable = [:]
    paramsMap.each { key, value ->
        if (value != null) {
            serializable[key.toString()] = value
        }
    }
    return yaml.dumpAsMap(serializable)
}

// Built-in values for the sieve-train options the pipeline always sets. They
// apply only where neither the --best_params file nor a launch parameter gives
// a value: a value passed at launch is an explicit choice and overrides the
// file, and the file overrides these built-in values.
def trainingDefaults() {
    return [
        epochs: 100,
        batch_size: 16,
        chunk_size: 3000,
        chunk_overlap: 0,
        aggregation_method: 'mean',
        gradient_accumulation_steps: 4,
        gradient_clip: 1.0,
        seed: 42,
        device: 'cuda',
        early_stopping: 10,
        hidden_dim: 64,
        num_attention_layers: 1,
        class_weighting: 'auto',
    ]
}

// Training options given explicitly at launch (train_* parameters left null are absent).
def launchTrainingParams(pipelineParams) {
    def p = pipelineParams
    def launch = [
        epochs: p.train_epochs != null ? (p.train_epochs as Integer) : null,
        batch_size: p.train_batch_size != null ? (p.train_batch_size as Integer) : null,
        chunk_size: p.train_chunk_size != null ? (p.train_chunk_size as Integer) : null,
        chunk_overlap: p.train_chunk_overlap != null ? (p.train_chunk_overlap as Integer) : null,
        aggregation_method: p.train_aggregation_method,
        gradient_accumulation_steps: p.train_gradient_accumulation_steps != null ? (p.train_gradient_accumulation_steps as Integer) : null,
        gradient_clip: p.train_gradient_clip != null ? (p.train_gradient_clip as Double) : null,
        seed: p.train_seed != null ? (p.train_seed as Integer) : null,
        device: p.train_device,
        early_stopping: p.train_early_stopping != null ? (p.train_early_stopping as Integer) : null,
        hidden_dim: p.train_hidden_dim != null ? (p.train_hidden_dim as Integer) : null,
        num_attention_layers: p.train_num_attention_layers != null ? (p.train_num_attention_layers as Integer) : null,
        class_weighting: p.train_class_weighting,
        lr: p.train_lr != null ? (p.train_lr as Double) : null,
        lambda_attr: p.train_lambda_attr != null ? (p.train_lambda_attr as Double) : null,
        latent_dim: p.train_latent_dim != null ? (p.train_latent_dim as Integer) : null,
        num_heads: p.train_num_heads != null ? (p.train_num_heads as Integer) : null,
        classifier_type: p.train_classifier_type,
    ]
    return launch.findAll { _key, value -> value != null }
}

// Keys explored by the grid search. In grid mode the grid value of these keys
// is the one under test, so a launch value does not replace it.
def gridSearchKeys() {
    return ['lr', 'lambda_attr', 'latent_dim', 'hidden_dim', 'num_attention_layers']
}

// Final training options: built-in values, then the file, then launch values.
// Population-structure settings come only from the pipeline parameters, never
// from a file, so every step of a run shares the design chosen at launch.
def resolveTrainingParams(fileParams, pipelineParams, excludeLaunchKeys = []) {
    def resolved = new java.util.LinkedHashMap(trainingDefaults())
    resolved.putAll(fileParams instanceof Map ? fileParams : [:])
    launchTrainingParams(pipelineParams).each { key, value ->
        if (!(key in excludeLaunchKeys)) {
            resolved.put(key, value)
        }
    }
    resolved.put('num_pcs', effectiveNumPcs(pipelineParams))
    return resolved
}

// Value of one top-level key (or of hyperparameters.<key>) in a YAML file; null if absent.
def readYamlValue(configPath, key) {
    def yaml = new org.yaml.snakeyaml.Yaml()
    def parsed = null
    java.nio.file.Files.newInputStream(asNioPath(configPath)).withCloseable { inputStream ->
        parsed = yaml.load(inputStream)
    }
    if (!(parsed instanceof Map)) {
        return null
    }
    if (parsed.containsKey(key)) {
        return parsed[key]
    }
    return parsed.hyperparameters instanceof Map ? parsed.hyperparameters[key] : null
}

def extractTrainingParams(configPath) {
    def allowedKeys = [
        'epochs',
        'batch_size',
        'chunk_size',
        'chunk_overlap',
        'aggregation_method',
        'gradient_accumulation_steps',
        'gradient_clip',
        'seed',
        'device',
        'early_stopping',
        'hidden_dim',
        'num_attention_layers',
        'lr',
        'lambda_attr',
        'latent_dim',
        'annotation_level',
        'num_heads',
        'num_workers',
        'classifier_type',
        'class_weighting',
    ] as Set

    def yaml = new org.yaml.snakeyaml.Yaml()
    def parsed = null
    def resolvedPath = asNioPath(configPath)
    java.nio.file.Files.newInputStream(resolvedPath).withCloseable { inputStream ->
        parsed = yaml.load(inputStream)
    }
    parsed = parsed instanceof Map ? parsed : [:]

    if (parsed.hyperparameters instanceof Map) {
        parsed = parsed.hyperparameters
    }

    def trainingParams = [:]
    parsed.each { key, value ->
        if (value != null) {
            def normalizedKey = key.toString().replace('-', '_')
            if (normalizedKey in allowedKeys) {
                trainingParams[normalizedKey] = value
            }
        }
    }

    return trainingParams
}

def buildTrainingGrid(baseTrainParams, lrValues, lambdaAttrValues, latentDimValues, hiddenDimValues, layerValues) {
    def lrList = splitCsvValues(lrValues).collect { value -> value as Double }
    def lambdaList = splitCsvValues(lambdaAttrValues).collect { value -> value as Double }
    def latentList = splitCsvValues(latentDimValues).collect { value -> value as Integer }
    def hiddenList = splitCsvValues(hiddenDimValues).collect { value -> value as Integer }
    def layerList = splitCsvValues(layerValues).collect { value -> value as Integer }

    if (!lrList || !lambdaList || !latentList || !hiddenList || !layerList) {
        def missing = []
        if (!lrList) {
            missing << 'grid_lr'
        }
        if (!lambdaList) {
            missing << 'grid_lambda_attr'
        }
        if (!latentList) {
            missing << 'grid_latent_dim'
        }
        if (!hiddenList) {
            missing << 'grid_hidden_dim'
        }
        if (!layerList) {
            missing << 'grid_num_attention_layers'
        }
        throw new IllegalArgumentException("Training grid values cannot be empty: ${missing.join(', ')}")
    }

    def grid = []
    def runCounter = 0

    lrList.each { lr ->
        lambdaList.each { lambdaAttr ->
            latentList.each { latentDim ->
                hiddenList.each { hiddenDim ->
                    layerList.each { numAttentionLayers ->
                        runCounter += 1
                        def runParams = new java.util.LinkedHashMap(baseTrainParams ?: [:])
                        runParams.putAll([
                            run_id: String.format('grid_%03d', runCounter),
                            lr: lr,
                            lambda_attr: lambdaAttr,
                            latent_dim: latentDim,
                            hidden_dim: hiddenDim,
                            num_attention_layers: numAttentionLayers,
                        ])
                        grid << runParams
                    }
                }
            }
        }
    }

    return grid
}

def getWorkflowVersionString() {
    def versionString = ''
    if (workflow.manifest.version) {
        def prefixV = workflow.manifest.version[0] != 'v' ? 'v' : ''
        versionString += "${prefixV}${workflow.manifest.version}"
    }

    if (workflow.commitId) {
        def gitShortsha = workflow.commitId.substring(0, 7)
        versionString += "-g${gitShortsha}"
    }

    return versionString
}

def processVersionsFromYAML(yamlFile) {
    def yaml = new org.yaml.snakeyaml.Yaml()
    def yamlText = java.nio.file.Files.readString(asNioPath(yamlFile))
    def versions = yaml.load(yamlText).collectEntries { key, value -> [key.toString().tokenize(':')[-1], value] }
    return yaml.dumpAsMap(versions).trim()
}

def processVersionTupleToYAML(versionEntry) {
    def yaml = new org.yaml.snakeyaml.Yaml()
    def tupleEntry = versionEntry as java.util.List
    def toolVersions = new java.util.LinkedHashMap()
    toolVersions.put(tupleEntry[1].toString(), tupleEntry[2].toString())
    def processVersions = new java.util.LinkedHashMap()
    processVersions.put(tupleEntry[0].toString(), toolVersions)
    return yaml.dumpAsMap(processVersions).trim()
}

def normalizeVersionEntry(versionEntry) {
    if (versionEntry == null) {
        return null
    }
    if (versionEntry instanceof java.nio.file.Path || versionEntry instanceof java.io.File) {
        return processVersionsFromYAML(versionEntry)
    }
    if (versionEntry instanceof java.util.List && versionEntry.size() == 3) {
        return processVersionTupleToYAML(versionEntry)
    }
    return versionEntry.toString().trim()
}

def workflowVersionToYAML() {
    return """
    Workflow:
        ${workflow.manifest.name}: ${getWorkflowVersionString()}
        Nextflow: ${workflow.nextflow.version}
    """.stripIndent().trim()
}

def softwareVersionsToYAML(chVersions) {
    return chVersions
        .map { versionEntry -> normalizeVersionEntry(versionEntry) }
        .filter { versionEntry -> versionEntry }
        .unique()
        .mix(channel.of(workflowVersionToYAML()))
}

def imNotification(summaryParams, hookUrl) {
    def summary = [:]
    summaryParams
        .keySet()
        .sort()
        .each { group ->
            summary << summaryParams[group]
        }

    def miscFields = [:]
    miscFields['start'] = workflow.start
    miscFields['complete'] = workflow.complete
    miscFields['scriptfile'] = workflow.scriptFile
    miscFields['scriptid'] = workflow.scriptId
    if (workflow.repository) {
        miscFields['repository'] = workflow.repository
    }
    if (workflow.commitId) {
        miscFields['commitid'] = workflow.commitId
    }
    if (workflow.revision) {
        miscFields['revision'] = workflow.revision
    }
    miscFields['nxf_version'] = workflow.nextflow.version
    miscFields['nxf_build'] = workflow.nextflow.build
    miscFields['nxf_timestamp'] = workflow.nextflow.timestamp

    def msgFields = [:]
    msgFields['version'] = getWorkflowVersionString()
    msgFields['runName'] = workflow.runName
    msgFields['success'] = workflow.success
    msgFields['dateComplete'] = workflow.complete
    msgFields['duration'] = workflow.duration
    msgFields['exitStatus'] = workflow.exitStatus
    msgFields['errorMessage'] = workflow.errorMessage ?: 'None'
    msgFields['errorReport'] = workflow.errorReport ?: 'None'
    msgFields['commandLine'] = workflow.commandLine.replaceFirst(/ +--hook_url +[^ ]+/, '')
    msgFields['projectDir'] = workflow.projectDir
    msgFields['summary'] = summary << miscFields

    def engine = new groovy.text.GStringTemplateEngine()
    def jsonPath = hookUrl.contains('hooks.slack.com') ? 'slackreport.json' : 'adaptivecard.json'
    def jsonTemplateFile = new File("${workflow.projectDir}/assets/${jsonPath}")
    def jsonTemplate = engine.createTemplate(jsonTemplateFile).make(msgFields)
    def jsonMessage = jsonTemplate.toString()

    def post = new java.net.URL(hookUrl).openConnection()
    post.setRequestMethod('POST')
    post.setDoOutput(true)
    post.setRequestProperty('Content-Type', 'application/json')
    post.getOutputStream().write(jsonMessage.getBytes('UTF-8'))
    def postRC = post.getResponseCode()
    if (!postRC.equals(200)) {
        log.warn(post.getErrorStream().getText())
    }
}

// Levels of the items reaching a cross-level comparison: every ablation level exactly once.
// An empty set is allowed, since the comparison then does not run; a partial or duplicated
// set stops the run instead of producing a comparison over the wrong levels.
def checkComparisonLevels(items, String step) {
    if (!items) {
        return items
    }
    def levels = items.collect { item -> item[0].level as String }.sort()
    if (levels != ['L0', 'L1', 'L2', 'L3']) {
        error("${step}: expected one input for each of L0, L1, L2 and L3, found ${levels}")
    }
    return items
}

//
// Published layout and pipeline_info/manifest.tsv
//
// Every published item is [level, model, path under the cohort folder, source], where source
// is a file or directory in the work directory of the task that wrote it.
//

// Items for one trained model at one level: model files in ablation/<level>/<model>/, its
// results again beside the training history in training_histories/<level>/<model>/.
def trainingPublishItems(String level, String model, results, config, checkpoint) {
    return [
        tuple(level, model, "ablation/${level}/${model}/results.yaml", results),
        tuple(level, model, "ablation/${level}/${model}/config.yaml", config),
        tuple(level, model, "ablation/${level}/${model}/best_model.pt", checkpoint),
        tuple(level, model, "training_histories/${level}/${model}/results.yaml", results)
    ]
}

// Moves an item published under <section>/<level>/... to <section>/<newLevel>/...
def retargetLevel(String relPath, String newLevel) {
    def parts = relPath.tokenize('/')
    return parts.size() < 2 ? relPath : ([parts[0], newLevel] + parts.drop(2)).join('/')
}

def manifestHeader() {
    return ['cohort', 'level', 'model', 'path', 'process', 'task_hash', 'size', 'crc32c'].join('\t')
}

// CRC32C of a file, as 8 lowercase hexadecimal digits
def crc32c(java.nio.file.Path file) {
    def crc = new java.util.zip.CRC32C()
    file.withInputStream { input ->
        input.eachByte(1 << 20) { buffer, n -> crc.update(buffer, 0, n) }
    }
    return String.format('%08x', crc.getValue())
}

// Producing task of a work-directory path: the nearest parent holding .command.run, up to the
// work directory. Its process name, from the '### name:' line without quotes (single before
// Nextflow 26.10, double from it) and task tag, and its
// two-level work directory name (the task hash). Paths outside a task directory give '-'.
def taskOrigin(java.nio.file.Path dir, java.nio.file.Path workDir) {
    if (dir == null || dir == workDir || dir.nameCount == 0) {
        return [process: '-', hash: '-']
    }
    def commandRun = dir.resolve('.command.run')
    if (!java.nio.file.Files.exists(commandRun)) {
        return taskOrigin(dir.parent, workDir)
    }
    def nameLine = commandRun.readLines().find { line -> line.startsWith('### name:') }
    def process = nameLine ? nameLine.substring('### name:'.length()).trim().replaceAll(/^["']|["']$/, '').replaceAll(/ \(.*\)$/, '') : '-'
    return [process: process, hash: "${dir.parent.fileName}/${dir.fileName}".toString()]
}

// Manifest rows for one published item; a directory gives one row per file it contains
def manifestRows(String cohort, String level, String model, String relPath, java.nio.file.Path source, java.nio.file.Path workDir) {
    def origin = taskOrigin(source.parent, workDir)
    def isDir = java.nio.file.Files.isDirectory(source)
    def files = []
    if (isDir) {
        source.eachFileRecurse(groovy.io.FileType.FILES) { f -> files << f }
    } else {
        files << source
    }
    return files.sort().collect { f ->
        def published = isDir ? "${relPath}/${source.relativize(f)}" : relPath
        [cohort, level, model, published, origin.process, origin.hash, java.nio.file.Files.size(f), crc32c(f)].join('\t')
    }
}
