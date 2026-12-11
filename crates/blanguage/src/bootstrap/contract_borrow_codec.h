module bootstrap.contract_borrow_codec;
import codec.value_wire;

struct DecodedContractRelation { ReadStatus status; address graph; };
extern "C" void contract_write_address_root(address source,u64 storage_size,address output,
    cfn<void,address,address> write_storage,cfn<void,address,address> write_index,
    cfn<void,address,address> write_identity,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_storage) requires nonzero(write_index) requires nonzero(write_identity) requires nonzero(append);
extern "C" ReadStatus contract_read_address_root(Bytes input,inout u64 position,address context,address output,
    u64 storage_size,cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_identity,cfn<void,address> drop_borrow) on cpu
    requires nonzero(read_borrow) requires nonzero(read_index) requires nonzero(read_identity) requires nonzero(drop_borrow);
extern "C" void contract_write_address_origin(address output,address tables,address source,address arc_ptr,
    cfn<void,address,address> write_body,cfn<void,address> release_arc,
    cfn<Bytes,address> output_bytes,cfn<void,address,u64> output_truncate,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_body) requires nonzero(output_bytes)
    requires nonzero(output_truncate) requires nonzero(append);
extern "C" ReadStatus contract_read_address_origin(Bytes input,inout u64 position,address context,address tables,
    cfn<DecodedContractRelation,address> read_body,cfn<void,address> release_origin,
    inout address out_arc) on cpu
    requires nonzero(read_body) requires nonzero(release_origin);
extern "C" void contract_write_relation_op(address source,u64 payload_offset,u64 origin_size,u64 vec_size,address output,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_frame,
    cfn<void,address,address> write_fields,cfn<void,address,address> write_index,
    cfn<void,address,address> write_indices,cfn<void,address,address,u64> append) on cpu
    requires nonzero(payload_offset) requires nonzero(write_origin) requires nonzero(write_frame)
    requires nonzero(write_fields) requires nonzero(write_index) requires nonzero(write_indices) requires nonzero(append);
extern "C" ReadStatus contract_read_relation_op(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,u64 origin_size,u64 vec_size,u64 epoch_offset,
    cfn<ReadStatus,address,address> read_frame,cfn<ReadStatus,address,address> read_origin,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_indices,cfn<void,address> init_epoch,
    cfn<void,address> drop_origin,cfn<void,address> drop_fields) on cpu
    requires nonzero(payload_offset) requires nonzero(read_frame) requires nonzero(read_origin)
    requires nonzero(read_fields) requires nonzero(read_index) requires nonzero(read_indices)
    requires nonzero(init_epoch) requires nonzero(drop_origin) requires nonzero(drop_fields);
extern "C" void contract_write_ownership(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" void contract_write_address_identity(address source,address output,
    cfn<void,address,address> write_ids,cfn<void,address,address> write_storage,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_ids) requires nonzero(write_storage) requires nonzero(append);
extern "C" ReadStatus contract_read_address_identity(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_ids,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_ids) requires nonzero(read_borrow);
extern "C" void contract_write_borrow_source(address source,u64 payload_offset,u64 id_size,u64 vec_size,address output,
    cfn<void,address,address> write_id,cfn<void,address,address> write_indices,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_borrow,
    cfn<void,address,address> write_fields,cfn<void,address,address> write_index,
    cfn<void,address,address> write_outputs,cfn<void,address,address> write_guards,
    cfn<void,address,address> write_completions,cfn<void,address,address> write_projection,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(payload_offset) requires nonzero(write_id) requires nonzero(write_indices) requires nonzero(write_origin)
    requires nonzero(write_borrow) requires nonzero(write_fields) requires nonzero(write_index)
    requires nonzero(write_outputs) requires nonzero(write_guards) requires nonzero(write_completions)
    requires nonzero(write_projection) requires nonzero(append);
// The writer transfers one retained graph. The ordered key is a graph address,
// and the first member of a stored entry is its retained graph address.
extern "C" void contract_write_borrow_source_relation(address output,address tables,address graph,u64 root,
    cfn<i32,address,address> compare,cfn<void,address,address> write,
    cfn<void,address> release,cfn<Bytes,address> output_bytes,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(compare) requires nonzero(write) requires nonzero(release)
    requires nonzero(output_bytes) requires nonzero(append);
extern "C" void contract_clear_relations(address tables,u32 indexed) on cpu;
extern "C" ReadStatus contract_read_ownership(Bytes input,inout u64 position,address output) on cpu;
extern "C" ReadStatus contract_read_borrow_source(Bytes input,inout u64 position,address context,address tables,
    address output,u64 payload_offset,u64 id_size,u64 vec_size,inout address out_graph,inout u64 out_root,
    cfn<ReadStatus,address,address> read_id,cfn<ReadStatus,address,address> read_indices,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_outputs,cfn<ReadStatus,address,address> read_guards,
    cfn<ReadStatus,address,address> read_completions,cfn<ReadStatus,address,address> read_projection,
    cfn<DecodedContractRelation,address> read_relation,cfn<void,address> release_relation,
    cfn<void,address> drop_origin,cfn<void,address> drop_borrow,cfn<void,address> drop_fields,
    cfn<void,address> drop_outputs,cfn<void,address> drop_guards) on cpu
    requires nonzero(payload_offset) requires nonzero(read_id) requires nonzero(read_indices) requires nonzero(read_origin)
    requires nonzero(read_borrow) requires nonzero(read_fields) requires nonzero(read_index)
    requires nonzero(read_outputs) requires nonzero(read_guards) requires nonzero(read_completions)
    requires nonzero(read_projection) requires nonzero(read_relation) requires nonzero(release_relation)
    requires nonzero(drop_origin) requires nonzero(drop_borrow) requires nonzero(drop_fields)
    requires nonzero(drop_outputs) requires nonzero(drop_guards);
