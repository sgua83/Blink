module bootstrap.view_liveness_store;
import bootstrap.ast_storage;
import bootstrap.ordered_tree;

struct Bytes { address data; u64 length; };
struct PathView { address steps; u64 count; };
struct PathStep { Bytes field; u32 kind; u32 known; u32 index; };
enum Selection:u32 { Before=0; After=1; Invocation=2; Return=3; };
struct UseCursor { address live; u64 next; };
struct UseRow { PathView path; address excluded; u64 next; u32 present; };
struct PathPrefix { address prior; u64 length; PathStep step; };
struct ProjectionType { address element; u64 width; u64 fields; u32 view; u64 elements; };
struct ProjectionField { Bytes name; address type_owner; u64 first; };
struct ComponentProjection {
    cfn<ProjectionType,address> shape;
    cfn<ProjectionField,address,u64> field;
};

extern "C" void release_state(address state) on cpu;
extern "C" void select_point(address state,Span span,Selection selection) on cpu;
extern "C" UseCursor seek_use(address state,Bytes name) on cpu;
extern "C" UseRow read_use(UseCursor cursor,Bytes name) on cpu;
extern "C" bool selected_view_component(address type_owner,PathView path,address excluded,address path_prefix,
    u64 component,ComponentProjection host) on cpu
    requires nonzero(host.shape) requires nonzero(host.field);


struct StoredRange { usize first; usize end; PathView suffix; };
struct StoredLayout { address ty; Bytes name; u32 offset; u32 kind; };
struct StoredChild { address ty; PathStep prefix; u32 offset; u32 selected; };
struct StoredIndex { PathView suffix; PathStep prefix; u32 indexed; u32 whole; };
struct TransferWords { address words; usize count; usize depth; };
struct TransferDepth { usize depth; u32 present; };
struct ComponentTransfer {
    cfn<u32,address,usize> ensures memory(read) word;
    cfn<void,address,usize,usize> retain;
};
extern "C" StoredRange stored_range(address owner,PathView path,usize count,ComponentProjection host) on cpu
    requires nonzero(host.shape) requires nonzero(host.field);
extern "C" StoredChild stored_child(StoredLayout layout,PathView path,usize index) on cpu;
extern "C" StoredIndex stored_index(PathView path) on cpu;
extern "C" TransferDepth transfer_depth(address context,usize count,u32 word,
    cfn<TransferWords,address,usize> ensures memory(read) transfer) on cpu requires nonzero(transfer);
extern "C" void transfer_components(address parent,usize width,address child,usize count,u32 offset,
    address context,ComponentTransfer host) on cpu requires nonzero(host.word) requires nonzero(host.retain);

address make_location(Bytes name) on cpu;
void drop_location(address value) on cpu;
void append_field(address value,Bytes field) on cpu;
void append_index(address value,Optional<u32> index) on cpu;
address fresh() on cpu;
address copy(address live) on cpu;
void release_live_set(address live) on cpu;
bool equal(address left,address right) on cpu;
void read_place(address live,address value) on cpu;
void unite(address live,address other) on cpu;
void kill(address live,address written) on cpu;
void kill_name(address live,Bytes name) on cpu;
void put_point(address state,Span span,address before,address after,address invocation) on cpu;

address create_liveness_state() on cpu;
void publish_liveness_state(address state,address initial,address outputs) on cpu;
