include { ABLATION } from "../main"

workflow TEST_ABLATION {

    take:
    ch_selection_meta
    ch_preprocessed_keyed
    ch_sex_map_keyed
    ch_best_params_map_keyed
    ch_null_preprocessed_keyed
    ch_pc_map_keyed
    ch_split_keyed

    main:
    ABLATION(
        ch_selection_meta,
        ch_preprocessed_keyed,
        ch_sex_map_keyed,
        ch_best_params_map_keyed,
        ch_null_preprocessed_keyed,
        ch_pc_map_keyed,
        ch_split_keyed,
        // No main analysis in this harness: the ablation trains every level itself
        false,
        channel.empty(),
        channel.empty(),
        channel.empty(),
        channel.empty(),
        channel.empty(),
        channel.empty()
    )

    emit:
    versions = ABLATION.out.versions
}
