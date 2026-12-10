module bootstrap.source_writes_loop;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.integer_ranges;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.ownership_projection;
import bootstrap.condition_evaluation;
import bootstrap.source_writes_core;

u32 impl_has_loop_slot(address slots, usize slot) on cpu;
void impl_insert_loop_slot(inout OrderedTree slots, usize slot) on cpu;
enum LoopWriteKind:u32 { Move=0; Position=1; Contents=2; Memory=3; External=4; };
enum StorageWriteKind:u32 { Descendants=0; Frame=1; Bytes=2; };
struct LoopBytes { u64 begin; u64 end; };
struct StorageWrite { usize root; LoopBytes range; StorageWriteKind kind; };
struct ApplicationWriteSpan { address items; usize count; };
struct ApplicationWriteSlot {
    ApplicationWriteSpan sources;
    ApplicationWriteSpan words;
    usize width;
    u32 present;
};
struct ApplicationWriteHost {
    address context;
    cfn<ApplicationWriteSlot,address> next;
    cfn<void,address,address,usize,usize> forget;
};
void impl_forget_application_writes(ApplicationWriteSpan sources, ApplicationWriteSpan changed,
    ApplicationWriteHost host) on cpu requires nonzero(host.next) requires nonzero(host.forget);
struct LoopStorageSite { usize root; u32 descendants; u32 declared; };
struct LoopStoragePart { u32 word; u32 width; };
void impl_project_loop_storage(inout LoopStorage output, address locations, usize count,
    cfn<LoopStorageSite,address,usize> ensures memory(read) site,
    cfn<u32,address,usize> ensures memory(read) stride,
    address parts, usize part_count, u32 constant_index, u32 index) on cpu
    requires nonzero(site) requires nonzero(stride);
struct LoopLayoutPart { u32 scalar; u32 word; };
struct LoopRowInput { address values; usize count; };
void impl_loop_field_rows(address indices, usize count, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append);
void impl_loop_array_rows(u32 length, usize width, u32 exact, u32 index, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append);
void impl_loop_layout_rows(address source, address target, usize count, u32 offset, address context,
    cfn<void,address,usize,usize> append) on cpu requires nonzero(append);
u32 impl_loop_layout_covers(address source, address target, usize count, u32 offset,
    address rows, usize row_count, cfn<LoopRowInput,address,usize> read) on cpu requires nonzero(read);
enum LoopProjectionAction:u32 { Done=0; Memory=1; Position=2; };
struct LoopProjectionCursor { usize next; u32 unknown_storage; u32 external; };
struct LoopProjectionRequest { usize index; LoopProjectionAction action; };
struct LoopWriteInfo { LoopWriteKind kind; u32 address_write; u32 iterator; };
struct LoopContentsInfo { usize root; u32 found; u32 owns_resources; };
LoopProjectionRequest impl_advance_loop_projection(inout LoopProjectionCursor cursor,
    inout LoopStorage storage, usize count, address context,
    cfn<LoopWriteInfo,address,usize> write,
    cfn<LoopContentsInfo,address,usize> ensures memory(read) contents) on cpu
    requires nonzero(write) requires nonzero(contents);
enum LoopPosition:u32 { Missing=0; Local=1; Reference=2; Other=3; };
struct LoopMemoryCursor { usize next; address origin; u32 located; };
struct LoopMemoryOrigin { address source; u32 resource; u32 active; };
struct LoopMemoryOwner { address slots; address components; usize count; LoopPosition position; u32 present; };
struct LoopMemoryRequest { address origin; address resource; };
LoopMemoryRequest impl_advance_loop_memory(inout LoopMemoryCursor cursor, inout LoopProjectionCursor projection,
    inout OrderedTree locals, usize origins, address context,
    cfn<LoopMemoryOrigin,address,usize> ensures memory(read) origin,
    cfn<address,address,u32> resource, cfn<LoopMemoryOwner,address> owner,
    u32 resolved, u32 located) on cpu
    requires nonzero(origin) requires nonzero(resource) requires nonzero(owner);
void impl_record_loop_resource(inout LoopProjectionCursor cursor, u32 located) on cpu;
void impl_record_loop_position(inout LoopProjectionCursor cursor, LoopPosition position,
    u32 written, u32 has_binding, u32 direct) on cpu;
enum LoopElementWrite:u32 { Done=0; Bytes=1; Unknown=2; Contents=3; Position=4; };
struct LoopElementCursor { usize next; u32 raw; u32 deferred; };
struct LoopElementInfo { LoopWriteKind kind; u32 address_write; address memory; };
struct LoopElementRequest { usize index; LoopElementWrite action; address memory; };
LoopElementRequest impl_advance_loop_elements(inout LoopElementCursor cursor, usize count,
    address context, cfn<LoopElementInfo,address,usize> write) on cpu requires nonzero(write);
struct WriteIndexRange { u32 low; u32 high; };
WriteIndexRange impl_write_index_range(u32 constant, u32 index) on cpu;
enum AddressElementKind:u32 { End=0; Ignore=1; Direct=2; External=3; };
struct AddressElementOrigin {
    address resource;
    address condition;
    address operand;
    AddressElementKind kind;
    u32 writable;
    u32 constant;
    u32 index;
};
struct AddressElementStep { AddressElementOrigin origin; WriteIndexRange range; };
struct AddressElementHost {
    address context;
    cfn<AddressElementOrigin,address> next;
    cfn<u32,address> possible;
};
AddressElementStep impl_advance_address_element(AddressElementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible);
struct WriteComponentHost {
    address context;
    cfn<u32,address,usize> ensures memory(read) word;
    cfn<u32,address,usize> written;
    cfn<void,address,usize> emit;
};
void impl_select_write_components(usize count, address words, usize word_count, u32 memory,
    WriteComponentHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.written) requires nonzero(host.emit);
enum LoopResourceBorrow:u32 { Free=0; Held=1; Check=2; };
enum LoopRebind:u32 { Keep=0; Borrow=1; Forget=2; };
LoopRebind impl_select_loop_rebind(LoopResourceBorrow borrowed, bootstrap.c_function::Text name,
    usize count, address context, cfn<bootstrap.c_function::Text,address,usize> ensures memory(read) read_target) on cpu
    requires nonzero(read_target);
enum LoopComponentWrite:u32 { Done=0; All=1; Memory=2; OutsideElement=3; Contents=4; Position=5; Inspect=6; };
enum LoopComponentPhase:u32 { Begin=0; Scan=1; Inspect=2; };
struct LoopComponentCursor { usize next; LoopComponentPhase phase; };
struct LoopComponentOwner { u32 conditional; u32 owned; u32 unsigned_scalar; LoopPosition position; u32 cursor; };
struct LoopComponentRequest { usize index; LoopComponentWrite action; };
LoopComponentRequest impl_advance_loop_components(inout LoopComponentCursor cursor,
    read LoopComponentOwner owner, usize count, address context,
    cfn<LoopWriteKind,address,usize> kind, u32 same_element) on cpu requires nonzero(kind);
struct ElementOriginSource { address identity; usize component; u32 element; };
struct ElementOriginHost {
    address context;
    cfn<void,address,usize> row;
    cfn<ElementOriginSource,address> next;
    cfn<void,address,address,usize,u32> keep;
    cfn<void,address,usize> discard;
};
void impl_bind_element_origins(address registers, usize width, address writes, usize count,
    ElementOriginHost host) on cpu
    requires nonzero(host.row) requires nonzero(host.next) requires nonzero(host.keep) requires nonzero(host.discard);
struct LoopProofField { u32 word; u32 present; };
void impl_apply_loop_proof(u32 raw, u32 deferred, u32 scoped, u32 entry, usize count, address context,
    cfn<void,address> on_deferred, cfn<void,address> on_external, cfn<void,address,u32> on_forget) on cpu
    requires nonzero(on_deferred) requires nonzero(on_external) requires nonzero(on_forget);
void impl_loop_deferred_components(address words, usize word_count, address ranges, usize range_count,
    address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply);
void impl_loop_external_components(address selected, usize count, address words,
    address fields, usize field_count, address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply);
void impl_loop_local_inputs(address selected, usize count, address slots, read OrderedTree locals,
    address context, cfn<void,address,usize> apply) on cpu requires nonzero(apply);
