module bootstrap.contract_value_codec;
import codec.value_wire;
import bootstrap.contract_codec;

struct ContractValueFields {address proof;address literal;address ty;address regs;address uniform;address constant;};
struct ContractValueWriter {cfn<void,address,address> proof;cfn<void,address,address> literal;cfn<void,address,address> ty;cfn<void,address,address> regs;cfn<void,address,address> uniform;cfn<void,address,address> constant;};
struct ContractValueReader {cfn<ReadStatus,address,address> proof;cfn<ReadStatus,address,address> literal;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> regs;cfn<ReadStatus,address,address> uniform;cfn<ReadStatus,address,address> constant;};
enum InitializationSourceKind : u32 { Position=0; Task=1; };
struct ContractInitializationFields {address source;address when;};
struct ContractInitializationWriter {cfn<void,address,address> source;cfn<void,address,address> when;};
struct ContractInitializationReader {cfn<ReadStatus,address,address> source;cfn<ReadStatus,address,address> when;};
struct ContractDataPayloadFields {address root;address ty;address length;address ownership;address access;address count;address residency;address layout;address elements;address prefixes;};
struct ContractDataPayloadWriter {cfn<void,address,address> root;cfn<void,address,address> ty;cfn<void,address,address> length;cfn<void,address,address> ownership;cfn<void,address,address> access;cfn<void,address,address> count;cfn<void,address,address> residency;cfn<void,address,address> layout;cfn<void,address,address> elements;cfn<void,address,address> prefixes;};
struct ContractDataPayloadReader {cfn<ReadStatus,address,address> root;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> length;cfn<ReadStatus,address,address> ownership;cfn<ReadStatus,address,address> access;cfn<ReadStatus,address,address> count;cfn<ReadStatus,address,address> residency;cfn<ReadStatus,address,address> layout;cfn<ReadStatus,address,address> elements;cfn<ReadStatus,address,address> prefixes;};
struct ContractElementFactsFields { address result; address when; address first; address second; };
struct ContractElementFactsWriter {
    cfn<void,address,address> result;
    cfn<void,address,address> when;
    cfn<void,address,address> child;
};
struct ContractElementFactsReader {
    cfn<ReadStatus,address,address> result;
    cfn<ReadStatus,address,address> when;
    cfn<ReadStatus,address,address> child;
};
enum ContractDataLayoutKind : u32 { Declared=0; Parameter=1; };
struct ContractDataLayoutEntry { ContractDataLayoutKind kind; u64 parameter; };
struct ContractDataLayoutFields { address stride; address offset; };
struct ContractReturnedWriter {
    cfn<void,address,address> value;
    cfn<void,address,address> dataset;
    cfn<void,address,address> owned_value;
};
struct ContractReturnedReader {
    cfn<ReadStatus,address,address> value;
    cfn<ReadStatus,address,address> dataset;
    cfn<ReadStatus,address,address> owned_value;
};
struct ContractOwnedValuePayloadFields {address value;address payloads;address ownership;};
struct ContractOwnedValuePayloadWriter {cfn<void,address,address> value;cfn<void,address,address> payloads;cfn<void,address,address> ownership;};
struct ContractOwnedValuePayloadReader {cfn<ReadStatus,address,address> value;cfn<ReadStatus,address,address> payloads;cfn<ReadStatus,address,address> ownership;};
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
struct ContractInitializationSourceVariants{cfn<ReadStatus,address,address> position;cfn<ReadStatus,address,address> task;};
extern "C" void contract_write_value(address output,ContractValueFields fields,ContractValueWriter host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant);
extern "C" ReadStatus contract_read_value(address context,ContractValueFields fields,ContractValueReader host) on cpu requires nonzero(host.proof) requires nonzero(host.literal) requires nonzero(host.ty) requires nonzero(host.regs) requires nonzero(host.uniform) requires nonzero(host.constant);
extern "C" void contract_write_initialization_source(address output,InitializationSourceKind kind,address value,
    cfn<void,address,address> write,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write) requires nonzero(append);
extern "C" void contract_write_initialization(address output,ContractInitializationFields fields,ContractInitializationWriter host) on cpu requires nonzero(host.source) requires nonzero(host.when);
extern "C" ReadStatus contract_read_initialization(address context,ContractInitializationFields fields,ContractInitializationReader host) on cpu requires nonzero(host.source) requires nonzero(host.when);
extern "C" void contract_write_data_payload(address output,ContractDataPayloadFields fields,ContractDataPayloadWriter host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes);
extern "C" ReadStatus contract_read_data_payload(address context,ContractDataPayloadFields fields,ContractDataPayloadReader host) on cpu requires nonzero(host.root) requires nonzero(host.ty) requires nonzero(host.length) requires nonzero(host.ownership) requires nonzero(host.access) requires nonzero(host.count) requires nonzero(host.residency) requires nonzero(host.layout) requires nonzero(host.elements) requires nonzero(host.prefixes);
extern "C" void contract_write_element_facts(address output,ContractElementFactsKind kind,
    ContractElementFactsFields fields,ContractElementFactsWriter host,cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.result) requires nonzero(host.when) requires nonzero(host.child) requires nonzero(append);
extern "C" void contract_write_data_layout(address output,ContractDataLayoutEntry entry,
    ContractDataLayoutFields fields,cfn<void,address,address> value,cfn<void,address,address,u64> append) on cpu
    requires nonzero(value) requires nonzero(append);
extern "C" void contract_write_returned(address source,address output,ContractReturnedWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.value) requires nonzero(host.dataset) requires nonzero(host.owned_value)
    requires nonzero(append);
extern "C" void contract_write_owned_value_payload(address output,ContractOwnedValuePayloadFields fields,ContractOwnedValuePayloadWriter host) on cpu requires nonzero(host.value) requires nonzero(host.payloads) requires nonzero(host.ownership);
extern "C" ReadStatus contract_read_owned_value_payload(address context,ContractOwnedValuePayloadFields fields,ContractOwnedValuePayloadReader host) on cpu requires nonzero(host.value) requires nonzero(host.payloads) requires nonzero(host.ownership);
extern "C" void contract_write_task_guard(address output,ContractTaskGuardFields fields,ContractTaskGuardWriter host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs);
extern "C" ReadStatus contract_read_task_guard(address context,ContractTaskGuardFields fields,ContractTaskGuardReader host) on cpu requires nonzero(host.target) requires nonzero(host.ty) requires nonzero(host.clauses) requires nonzero(host.result) requires nonzero(host.model) requires nonzero(host.arguments) requires nonzero(host.returned) requires nonzero(host.inputs);
extern "C" void contract_write_task_completion(address output,ContractTaskCompletionFields fields,ContractTaskCompletionWriter host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent);
extern "C" ReadStatus contract_read_task_completion(address context,ContractTaskCompletionFields fields,ContractTaskCompletionReader host) on cpu requires nonzero(host.offset) requires nonzero(host.result) requires nonzero(host.layout) requires nonzero(host.task) requires nonzero(host.parent);
extern "C" void contract_write_task_projection(address output,u32 tag,u64 component,address payload,
    cfn<void,address,address> write_payload,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ReadStatus contract_read_task_projection(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u64 component,address source,address initialized,
    cfn<ReadStatus,address,address> read_source,cfn<ReadStatus,address,address> read_initialized) on cpu
    requires nonzero(read_source) requires nonzero(read_initialized);
extern "C" void contract_write_exclusion(address source,address output,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" ReadStatus contract_read_exclusion(Bytes input,inout u64 position,address output) on cpu;
extern "C" void contract_write_position_access(address output,ContractPositionAccessFields fields,ContractPositionAccessWriter host) on cpu requires nonzero(host.layout) requires nonzero(host.written) requires nonzero(host.writable) requires nonzero(host.initialized);
extern "C" ReadStatus contract_read_position_access(address context,ContractPositionAccessFields fields,ContractPositionAccessReader host) on cpu requires nonzero(host.layout) requires nonzero(host.written) requires nonzero(host.writable) requires nonzero(host.initialized);
extern "C" void contract_write_view_access(address output,u32 tag,u32 scalar,
    address first,address second,address third,address fourth,
    cfn<void,address,address> write_first,cfn<void,address,address> write_second,
    cfn<void,address,address> write_third,cfn<void,address,address> write_fourth,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus contract_read_view_access(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u32 scalar,
    address first_borrow,address second_borrow,address kind,address when_slot,
    address position_slot,address access_slot,address index_slot,address initialized_slot,
    cfn<ReadStatus,address,address> read_borrow,cfn<ReadStatus,address,address> read_kind,
    cfn<ReadStatus,address,address> read_when,cfn<ReadStatus,address,address> read_position,
    cfn<ReadStatus,address,address> read_access,cfn<ReadStatus,address,address> read_index,
    cfn<ReadStatus,address,address> read_initialized) on cpu
    requires nonzero(read_borrow) requires nonzero(read_kind) requires nonzero(read_when)
    requires nonzero(read_position) requires nonzero(read_access) requires nonzero(read_index)
    requires nonzero(read_initialized);
extern "C" ReadStatus contract_read_initialization_source(Bytes input,inout u64 position,address context,address output,ContractInitializationSourceVariants host) on cpu requires nonzero(host.position) requires nonzero(host.task);
extern "C" ReadStatus contract_read_element_facts(Bytes input,inout u64 position,address context,
    ContractElementFactsFields fields,ContractElementFactsReader host,inout ContractElementFactsKind kind) on cpu
    requires nonzero(host.result) requires nonzero(host.when) requires nonzero(host.child);
extern "C" ReadStatus contract_read_data_layout(Bytes input,inout u64 position,address context,
    ContractDataLayoutFields fields,cfn<ReadStatus,address,address> value,inout ContractDataLayoutEntry entry) on cpu
    requires nonzero(value);
extern "C" ReadStatus contract_read_returned(Bytes input,inout u64 position,address context,address output,
    ContractReturnedReader host) on cpu
    requires nonzero(host.value) requires nonzero(host.dataset) requires nonzero(host.owned_value);
