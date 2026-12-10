module bootstrap.call_arguments_address;
import bootstrap.ast_storage;
import bootstrap.borrow_storage;
import codec.ir_dataflow;
import bootstrap.call_arguments_types;

struct AddressTailResult { u32 size; usize count; };
enum AddressSourceKind:u32 { Position=0; Inactive=1; Other=2; };
enum AddressSourceWalk:u32 { Write=0; DerivedRegion=1; };
u32 impl_walk_address_sources(BorrowEdgeGroup sources, u32 unavailable, AddressSourceWalk walk,
    address path, address context,
    cfn<AddressSourceKind,address> classify, cfn<u32,address> possible,
    cfn<u32,address,address,address> visit) on cpu
    requires nonzero(sources.stride) requires nonzero(classify)
    requires nonzero(possible) requires nonzero(visit);
enum OriginSourceKind:u32 { Position=0; Inactive=1; External=2; Other=3; };
enum OriginSourceAction:u32 { Direct=0; Project=1; Inactive=2; External=3; Retain=4; Pending=5; };
void impl_normalize_address_origin(address sources, u32 pending, address base, address context,
    cfn<OriginSourceKind,address,address> classify,
    cfn<void,address,OriginSourceAction,address,address> emit) on cpu
    requires nonzero(classify) requires nonzero(emit);
enum OriginProjectionResult:u32 { Missing=0; ReadOnly=1; Writable=2; };
struct OriginProjectionInput {
    address selected_words; address selected_init; usize selected_count;
    PartSlice parent_parts; address parent_words; address parent_init;
    u32 selected_writable; u32 parent_writable;
    address out_words; address out_init; address out_sources;
};
OriginProjectionResult impl_project_address_origin(OriginProjectionInput input) on cpu;
enum AddressPositionRoot:u32 { Other=0; Derived=1; Dataset=2; };
enum AddressPositionResultKind:u32 { Missing=0; Stored=1; Initialized=2; Resolved=3; };
struct AddressPositionResult { AddressPositionResultKind kind; usize slot; };
AddressPositionResult impl_address_position_at(u32 word, PartSlice parts, address initialized,
    u32 stored, u32 pending, AddressPositionRoot root, address sources,
    cfn<u32,address> possible, address context, cfn<u32,address,address,usize,u32> resolve) on cpu
    requires nonzero(possible) requires nonzero(resolve);
enum ContentStorageKind:u32 { Separate=0; Direct=1; Indexed=2; };
enum ContentWriteCoverage:u32 { Disjoint=0; Partial=1; Complete=2; };
struct ContentWriteHost {
    address context;
    cfn<u32,address> same_index;
    cfn<u32,address> same_word;
    cfn<u32,address> same_position;
    cfn<u32,address> may_write;
};
ContentWriteCoverage impl_classify_content_write(ContentStorageKind storage, u32 has_position,
    ContentWriteHost host) on cpu requires nonzero(host.same_index) requires nonzero(host.same_word)
    requires nonzero(host.same_position) requires nonzero(host.may_write);
u32 impl_borrowed_address_positions(usize fields, BorrowEdgeGroup sources,
    cfn<AddressSourceKind,address> classify, cfn<u32,address> possible,
    address context, cfn<u32,address,address,usize,u32> field) on cpu
    requires nonzero(sources.stride) requires nonzero(classify)
    requires nonzero(possible) requires nonzero(field);
enum AddressLayoutKind:u32 { Trusted=0; Parent=1; Relation=2; Unknown=3; };
u32 impl_address_layout_valid(BorrowEdgeGroup sources, address base,
    cfn<AddressLayoutKind,address,address> classify,
    cfn<u32,address> validate) on cpu
    requires nonzero(sources.stride) requires nonzero(classify) requires nonzero(validate);
enum AddressOriginRoot:u32 { External=0; Derived=1; Dataset=2; Stored=3; Parameter=4; Resource=5; };
enum AddressOriginQuery:u32 { Storage=0; Symbolic=1; };
enum AddressOriginSource:u32 { Position=0; Symbolic=1; Relation=2; Other=3; };
enum AddressOriginResult:u32 { False=0; True=1; CheckPossible=2; };
AddressOriginResult impl_query_address_origin(AddressOriginRoot root, AddressOriginQuery query,
    address sources, address path,
    cfn<AddressOriginSource,address> classify, cfn<u32,address,address> check) on cpu
    requires nonzero(classify) requires nonzero(check);
enum AddressElementKind:u32 { Ignore=0; Direct=1; External=2; };
struct AddressElementOrigin {
    address resource;
    address operand;
    AddressElementKind kind;
    u32 writable;
    u32 constant;
    u32 index;
};
void impl_collect_address_elements(BorrowEdgeGroup sources, address context,
    cfn<AddressElementOrigin,address> inspect, cfn<u32,address> possible,
    cfn<void,address,AddressElementKind,address,address,address,u32,u32> emit) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect)
    requires nonzero(possible) requires nonzero(emit);
enum AddressOriginBindingMode:u32 { Substitute=0; Outputs=1; Call=2; };
struct OriginBindPlan {
    u32 parameter;
    u32 unresolved_parameter;
    u32 bind_borrow;
    u32 bind_external;
    u32 clear_positions;
    u32 bind_index;
};
OriginBindPlan impl_bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode) on cpu;
struct AddressIdentitySources { address records; usize count; u32 present; };
address impl_bind_address_identity_values(address original, address output,
    AddressOriginBindingMode mode, address context,
    cfn<address,address,address> bound_address,
    cfn<AddressIdentitySources,address,address> sources) on cpu
    requires nonzero(bound_address) requires nonzero(sources);
enum AddressJoinAction:u32 { Keep=0; Unknown=1; Conditional=2; Union=3; };
void impl_join_address_identities(usize width, u32 conditional, address context,
    cfn<u32,address,usize> classify,
    cfn<void,address,usize,AddressJoinAction> emit) on cpu
    requires nonzero(classify) requires nonzero(emit);
struct AddressRequirements { u32 writable; u32 initialized; u32 atomic; };
enum AddressViolation:u32 { None=0; Inactive=1; Layout=2; Atomic=3; ReadOnly=4; Uninitialized=5; };
AddressViolation impl_validate_address_requirements(
    BorrowEdgeGroup sources, AddressRequirements required, address layout, address call_path,
    cfn<address,address> position_origin,
    cfn<u32,address,address> valid_layout,
    cfn<u32,address,address> blink_storage,
    cfn<u32,address> writable,
    cfn<u32,address> initialized,
    cfn<u32,address> possible) on cpu
    requires nonzero(sources.stride)
    requires nonzero(position_origin) requires nonzero(valid_layout)
    requires nonzero(blink_storage) requires nonzero(writable)
    requires nonzero(initialized) requires nonzero(possible);
AddressTailResult impl_address_tail(PartSlice parts, u32 size, u32 first, address out_indices, address out_offsets) on cpu;
struct ExternalPositionFacts {u32 cpu;u32 explicit_type;u64 arguments;u32 owns;u32 views;u32 empty;u32 present;u32 external;u32 identity;u32 constant;};
enum ExternalPositionNeed:u32 {BadTarget=0;BadArguments=1;Type=2;Owned=3;BadLayout=4;Argument=5;Empty=6;RequireAddress=7;Borrow=8;Requirement=9;BorrowKind=10;Identity=11;KnownBits=12;ConstantIdentity=13;DynamicIdentity=14;Reword=15;Low=16;High=17;ReadyExternal=18;ReadyBorrowed=19;};
struct ExternalPositionStep {Phase cursor;ExternalPositionNeed need;};
ExternalPositionStep impl_external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu;
u32 impl_data_external_sources(u32 pending, BorrowEdgeGroup sources,
    cfn<u32,address> is_external) on cpu
    requires nonzero(sources.stride) requires nonzero(is_external);
