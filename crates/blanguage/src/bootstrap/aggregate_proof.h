module bootstrap.aggregate_proof;
import bootstrap.aggregate_positions;
import bootstrap.ownership_position;
import bootstrap.proof_columns;
import bootstrap.value_proof_capture;

extern "C" address collect_owned_choices(
    address targets, usize target_count,
    address owner, usize owner_count,
    PositionView positions,
    cfn<u32, address, address> equal
) on cpu requires nonzero(equal);

extern "C" void drop_owned_choices(address choices) on cpu;

extern "C" usize fill_owned_choice_origins(
    address origins, usize width, address choices, usize base_register, address out_components
) on cpu;

extern "C" address select_aggregate_facts(
    address path,
    address environment,
    address cache,
    ValueProofSource source,
    ValueProofSource element,
    address choices,
    usize fixed_count,
    PositionIndex fixed_index,
    address registers,
    usize register_count,
    ProofStorageRows field_host,
    cfn<void, address, address, usize> join_extra,
    cfn<address, address> capture_env,
    address out_proof
) on cpu
    requires nonzero(field_host.views.stride) requires nonzero(field_host.views.drop)
    requires nonzero(field_host.views.empty) requires nonzero(field_host.views.copy)
    requires nonzero(field_host.addresses.stride) requires nonzero(field_host.addresses.drop)
    requires nonzero(field_host.addresses.empty) requires nonzero(field_host.addresses.copy)
    requires nonzero(join_extra) requires nonzero(capture_env);
