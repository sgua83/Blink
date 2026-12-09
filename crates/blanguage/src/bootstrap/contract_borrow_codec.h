module bootstrap.contract_borrow_codec;
import codec.value_wire;

struct ContractAddressOriginFields {address root;address layout;address base;address words;address writable;address initialized;};
struct ContractAddressOriginWriter {cfn<void,address,address> root;cfn<void,address,address> layout;cfn<void,address,address> base;cfn<void,address,address> words;cfn<void,address,address> writable;cfn<void,address,address> initialized;};
struct ContractAddressOriginReader {cfn<ReadStatus,address,address> root;cfn<ReadStatus,address,address> layout;cfn<ReadStatus,address,address> base;cfn<ReadStatus,address,address> words;cfn<ReadStatus,address,address> writable;cfn<ReadStatus,address,address> initialized;};
struct DecodedContractRelation { ReadStatus status; address graph; };
extern "C" void contract_write_address_root(address output,u32 tag,u64 first_u64,u64 second_u64,address first_payload,address second_payload,cfn<void,address,address> write_first,cfn<void,address,address> write_second,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus contract_read_address_root(Bytes input,inout u64 position,address context,inout u32 tag,inout u64 first_u64,inout u64 second_u64,address borrow,address index,address identity,cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_index,cfn<ReadStatus,address,address> read_identity) on cpu requires nonzero(read_borrow) requires nonzero(read_index) requires nonzero(read_identity);
extern "C" void contract_write_relation_op(address output,u32 tag,u32 word_value,u32 has_frame,u64 frame_value,address first_payload,address second_payload,cfn<void,address,address> write_first,cfn<void,address,address> write_second,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus contract_read_relation_op(Bytes input,inout u64 position,address context,inout u32 tag,inout u32 word_value,inout u32 has_frame,inout u64 frame_value,address origin,address fields,address index,address indices,cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,cfn<ReadStatus,address,address> read_indices) on cpu requires nonzero(read_origin) requires nonzero(read_fields) requires nonzero(read_index) requires nonzero(read_indices);
extern "C" void contract_write_ownership(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" void contract_write_address_identity(address output,u32 tag,u64 bits,address payload,cfn<void,address,address> write_payload,cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus contract_read_address_identity(Bytes input,inout u64 position,address context,inout u32 tag,inout u64 bits,address ids,address borrow,cfn<ReadStatus,address,address> read_ids,cfn<ReadStatus,address,address> read_borrow) on cpu requires nonzero(read_ids) requires nonzero(read_borrow);
extern "C" void contract_write_address_origin(address output,ContractAddressOriginFields fields,ContractAddressOriginWriter host) on cpu requires nonzero(host.root) requires nonzero(host.layout) requires nonzero(host.base) requires nonzero(host.words) requires nonzero(host.writable) requires nonzero(host.initialized);
extern "C" ReadStatus contract_read_address_origin(address context,ContractAddressOriginFields fields,ContractAddressOriginReader host) on cpu requires nonzero(host.root) requires nonzero(host.layout) requires nonzero(host.base) requires nonzero(host.words) requires nonzero(host.writable) requires nonzero(host.initialized);
extern "C" void contract_write_borrow_source(address output,u32 tag,u32 word_value,
    address p0,address p1,address p2,address p3,address p4,
    cfn<void,address,address> w0,cfn<void,address,address> w1,cfn<void,address,address> w2,
    cfn<void,address,address> w3,cfn<void,address,address> w4,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
// The writer transfers one retained graph. The ordered key is a graph address,
// and the first member of a stored entry is its retained graph address.
extern "C" void contract_write_borrow_source_relation(address output,address relations,address graph,u64 root,
    cfn<i32,address,address> compare,cfn<void,address,address> write,
    cfn<void,address> release,cfn<void,address,address,u64> append) on cpu
    requires nonzero(compare) requires nonzero(write) requires nonzero(release) requires nonzero(append);
extern "C" void contract_clear_relations(address relations,u32 indexed,cfn<void,address> release) on cpu requires nonzero(release);
extern "C" ReadStatus contract_read_ownership(Bytes input,inout u64 position,inout u32 kind) on cpu;
extern "C" ReadStatus contract_read_borrow_source(Bytes input,inout u64 position,address context,address relations,
    inout u32 tag,inout u32 word_value,inout address out_graph,inout u64 out_root,
    address id,address indices,address origin,address first_borrow,address second_borrow,
    address fields,address index,address outputs,address guards,address completions,address projection,
    cfn<ReadStatus,address,address> read_id,cfn<ReadStatus,address,address> read_indices,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow,
    cfn<ReadStatus,address,address> read_fields,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_outputs,cfn<ReadStatus,address,address> read_guards,
    cfn<ReadStatus,address,address> read_completions,cfn<ReadStatus,address,address> read_projection,
    cfn<DecodedContractRelation,address> read_relation) on cpu
    requires nonzero(read_id) requires nonzero(read_indices) requires nonzero(read_origin)
    requires nonzero(read_borrow) requires nonzero(read_fields) requires nonzero(read_index)
    requires nonzero(read_outputs) requires nonzero(read_guards) requires nonzero(read_completions)
    requires nonzero(read_projection) requires nonzero(read_relation);
