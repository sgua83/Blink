module bootstrap.native_canonical;
import bootstrap.borrow_storage;

enum SourceAccess:u32 { Value = 0; Read = 1; InOut = 2; Other = 3; };
struct BorrowSourceCursor { u64 front; u64 back; };
struct CanonicalList { address records; u64 root; u64 count; u64 capacity; };
struct CanonicalSourcePlan { u32 bind_storage; usize content_count; usize resource_count; };
struct CanonicalPrefixStep { u32 bind; usize next_slot; };
struct CanonicalResourcePlan { u32 borrowed; usize depth; u32 bind_root; u32 written; usize written_index; };

extern "C" BorrowSourceCursor borrow_source_cursor(BorrowEdgeGroup sources) on cpu
    requires nonzero(sources.stride);
extern "C" address borrow_source_next(BorrowEdgeGroup sources, inout BorrowSourceCursor cursor) on cpu
    requires nonzero(sources.stride);
extern "C" void canonical_list_drop(inout CanonicalList list) on cpu;
extern "C" void collect_source_models(address model, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, inout CanonicalList out) on cpu
    requires nonzero(payloads);
extern "C" void collect_prefix_models(address model, usize owner_payloads, usize data_elements,
    cfn<address,address,address> payloads, inout CanonicalList out) on cpu
    requires nonzero(payloads);
extern "C" CanonicalSourcePlan canonical_source_plan(SourceAccess access, u32 dataset, u32 tile,
    usize content_width, usize resources) on cpu;
extern "C" CanonicalPrefixStep canonical_prefix_step(usize slot, u32 dataset, u32 reference, usize width) on cpu;
extern "C" CanonicalResourcePlan canonical_resource_plan(usize depth, usize model, u32 borrowed) on cpu;
extern "C" u64 seed_completion_input(address inputs, u64 input_count, u64 target) on cpu;
