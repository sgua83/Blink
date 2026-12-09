module bootstrap.contract_value_codec;
import codec.value_wire;
import bootstrap.contract_codec;

struct ContractValueFields {address proof;address literal;address ty;address regs;address uniform;address constant;};
struct ContractValueWriter {cfn<void,address,address> proof;cfn<void,address,address> literal;cfn<void,address,address> ty;cfn<void,address,address> regs;cfn<void,address,address> uniform;cfn<void,address,address> constant;};
struct ContractValueReader {cfn<ReadStatus,address,address> proof;cfn<ReadStatus,address,address> literal;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> regs;cfn<ReadStatus,address,address> uniform;cfn<ReadStatus,address,address> constant;};
struct ContractDataPayloadFields {address root;address ty;address length;address ownership;address access;address count;address residency;address layout;address elements;address prefixes;};
struct ContractDataPayloadWriter {cfn<void,address,address> root;cfn<void,address,address> ty;cfn<void,address,address> length;cfn<void,address,address> ownership;cfn<void,address,address> access;cfn<void,address,address> count;cfn<void,address,address> residency;cfn<void,address,address> layout;cfn<void,address,address> elements;cfn<void,address,address> prefixes;};
struct ContractDataPayloadReader {cfn<ReadStatus,address,address> root;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> length;cfn<ReadStatus,address,address> ownership;cfn<ReadStatus,address,address> access;cfn<ReadStatus,address,address> count;cfn<ReadStatus,address,address> residency;cfn<ReadStatus,address,address> layout;cfn<ReadStatus,address,address> elements;cfn<ReadStatus,address,address> prefixes;};
struct ContractTaskGuardFields {address target;address ty;address clauses;address result;address model;address arguments;address returned;address inputs;};
struct ContractTaskGuardWriter {cfn<void,address,address> target;cfn<void,address,address> ty;cfn<void,address,address> clauses;cfn<void,address,address> result;cfn<void,address,address> model;cfn<void,address,address> arguments;cfn<void,address,address> returned;cfn<void,address,address> inputs;};
struct ContractTaskGuardReader {cfn<ReadStatus,address,address> target;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> clauses;cfn<ReadStatus,address,address> result;cfn<ReadStatus,address,address> model;cfn<ReadStatus,address,address> arguments;cfn<ReadStatus,address,address> returned;cfn<ReadStatus,address,address> inputs;};
struct ContractTaskCompletionFields {address offset;address result;address layout;address task;address parent;};
struct ContractTaskCompletionWriter {cfn<void,address,address> offset;cfn<void,address,address> result;cfn<void,address,address> layout;cfn<void,address,address> task;cfn<void,address,address> parent;};
struct ContractTaskCompletionReader {cfn<ReadStatus,address,address> offset;cfn<ReadStatus,address,address> result;cfn<ReadStatus,address,address> layout;cfn<ReadStatus,address,address> task;cfn<ReadStatus,address,address> parent;};
struct ContractExclusion { u32 tag; u32 access; };
struct ContractPositionAccessFields {address layout;address written;address writable;address initialized;};
struct ContractPositionAccessWriter {cfn<void,address,address> layout;cfn<void,address,address> written;cfn<void,address,address> writable;cfn<void,address,address> initialized;};
struct ContractPositionAccessReader {cfn<ReadStatus,address,address> layout;cfn<ReadStatus,address,address> written;cfn<ReadStatus,address,address> writable;cfn<ReadStatus,address,address> initialized;};
extern "C" void contract_write_value(address output,ContractValueFields fields,ContractValueWriter host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant);
extern "C" ReadStatus contract_read_value(address context,ContractValueFields fields,ContractValueReader host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant);
extern "C" void contract_write_initialization_source(address source,address output,
    cfn<void,address,address> write_origin,cfn<void,address,address> write_borrow,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_origin) requires nonzero(write_borrow) requires nonzero(append);
extern "C" void contract_write_data_payload(address output,ContractDataPayloadFields fields,ContractDataPayloadWriter host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes);
extern "C" ReadStatus contract_read_data_payload(address context,ContractDataPayloadFields fields,ContractDataPayloadReader host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes);
extern "C" void contract_write_element_facts(address source,address output,
    cfn<void,address,address> write_result,cfn<void,address,address> write_when,
    cfn<void,address,address> write_child,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_result) requires nonzero(write_when) requires nonzero(write_child) requires nonzero(append);
extern "C" void contract_write_data_layout(address source,u64 value_size,address output,
    cfn<void,address,address> value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(value) requires nonzero(append);
extern "C" void contract_write_returned(address source,address output,
    cfn<void,address,address> write_value,cfn<void,address,address> write_dataset,
    cfn<void,address,address> write_owned_value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_value) requires nonzero(write_dataset) requires nonzero(write_owned_value)
    requires nonzero(append);
extern "C" void contract_write_task_guard(address output,ContractTaskGuardFields fields,ContractTaskGuardWriter host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs);
extern "C" ReadStatus contract_read_task_guard(address context,ContractTaskGuardFields fields,ContractTaskGuardReader host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs);
extern "C" void contract_write_task_completion(address output,ContractTaskCompletionFields fields,ContractTaskCompletionWriter host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent);
extern "C" ReadStatus contract_read_task_completion(address context,ContractTaskCompletionFields fields,ContractTaskCompletionReader host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent);
extern "C" void contract_write_task_projection(address source,address output,
    cfn<void,address,address> write_source,cfn<void,address,address> write_initialized,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_source) requires nonzero(write_initialized) requires nonzero(append);
extern "C" ReadStatus contract_read_task_projection(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_source,cfn<ReadStatus,address,address> read_initialized) on cpu
    requires nonzero(read_source) requires nonzero(read_initialized);
extern "C" void contract_write_exclusion(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ReadStatus contract_read_exclusion(Bytes input,inout u64 position,address output) on cpu;
extern "C" void contract_write_position_access(address output,ContractPositionAccessFields fields,ContractPositionAccessWriter host) on cpu requires nonzero(host.layout) requires nonzero(host.written) requires nonzero(host.writable) requires nonzero(host.initialized);
extern "C" ReadStatus contract_read_position_access(address context,ContractPositionAccessFields fields,ContractPositionAccessReader host) on cpu requires nonzero(host.layout) requires nonzero(host.written) requires nonzero(host.writable) requires nonzero(host.initialized);
extern "C" void contract_write_view_access(address source,u64 payload_offset,u64 borrow_size,u64 when_size,
    u64 vec_size,u64 index_size,u64 atomic_offset,address output,
    cfn<void,address,address> write_borrow,cfn<void,address,address> write_kind,
    cfn<void,address,address> write_when,cfn<void,address,address> write_position,
    cfn<void,address,address> write_access,cfn<void,address,address> write_index,
    cfn<void,address,address> write_initialized,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_borrow) requires nonzero(write_kind) requires nonzero(write_when)
    requires nonzero(write_position) requires nonzero(write_access) requires nonzero(write_index)
    requires nonzero(write_initialized) requires nonzero(append);
extern "C" ReadStatus contract_read_view_access(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,u64 borrow_size,u64 when_size,u64 vec_size,u64 index_size,u64 atomic_offset,
    cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_kind,
    cfn<ReadStatus,address,address> read_when,cfn<ReadStatus,address,address> read_position,
    cfn<ReadStatus,address,address> read_access,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_initialized,
    cfn<void,address> drop_borrow,cfn<void,address> drop_when,cfn<void,address> drop_initialized) on cpu
    requires nonzero(read_borrow) requires nonzero(read_kind) requires nonzero(read_when)
    requires nonzero(read_position) requires nonzero(read_access) requires nonzero(read_index)
    requires nonzero(read_initialized) requires nonzero(drop_borrow) requires nonzero(drop_when)
    requires nonzero(drop_initialized);
extern "C" ReadStatus contract_read_initialization_source(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_origin,cfn<ReadStatus,address,address> read_borrow) on cpu
    requires nonzero(read_origin) requires nonzero(read_borrow);
extern "C" ReadStatus contract_read_element_facts(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_result,cfn<ReadStatus,address,address> read_when,
    cfn<ReadStatus,address,address> read_boxed_when,cfn<ReadStatus,address,address> read_child,
    cfn<void,address> drop_when,cfn<void,address> drop_child) on cpu
    requires nonzero(read_result) requires nonzero(read_when) requires nonzero(read_boxed_when)
    requires nonzero(read_child) requires nonzero(drop_when) requires nonzero(drop_child);
extern "C" ReadStatus contract_read_data_layout(Bytes input,inout u64 position,address context,address output,
    u64 value_size,cfn<ReadStatus,address,address> read_value,cfn<void,address> drop_value) on cpu
    requires nonzero(read_value) requires nonzero(drop_value);
extern "C" ReadStatus contract_read_returned(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_value,cfn<ReadStatus,address,address> read_dataset,
    cfn<ReadStatus,address,address> read_owned_value) on cpu
    requires nonzero(read_value) requires nonzero(read_dataset) requires nonzero(read_owned_value);
