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
struct ProjectionType { address element; u64 width; u64 fields; u32 view; };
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
