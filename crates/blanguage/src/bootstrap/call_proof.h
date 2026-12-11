module bootstrap.call_proof;
import bootstrap.call_domain;
import bootstrap.proof_columns;

extern "C" void project_call_clauses(
    address scope,
    address roots,
    usize root_count,
    u32 shared,
    CallLookupState state,
    address cache,
    u32 numeric_mode,
    address numeric_other,
    address out_clauses
) on cpu requires nonzero(state.lookup);

extern "C" address create_public_guard_table() on cpu;
extern "C" void drop_public_guard_table(address table_ptr) on cpu;
extern "C" u32 public_guard_possible(address table_ptr, address source_slot, address cache) on cpu;
extern "C" address public_guard_project(
    address table_ptr, address source_slot, CallLookupState state, address cache
) on cpu requires nonzero(state.lookup);

extern "C" void project_call_proof(
    address source,
    address components,
    usize component_count,
    address output,
    CallLookupState state,
    address cache
) on cpu requires nonzero(state.lookup);

extern "C" void project_proof_addresses(
    address source,
    address output_addresses,
    u32 priority,
    CallLookupState state,
    ProofStorageRows host,
    address map_ctx,
    cfn<u32, address> has_addr,
    cfn<void, address, address, address> map_addr
) on cpu requires nonzero(state.lookup)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty)
    requires nonzero(host.addresses.copy) requires nonzero(host.addresses.drop)
    requires nonzero(has_addr) requires nonzero(map_addr);
