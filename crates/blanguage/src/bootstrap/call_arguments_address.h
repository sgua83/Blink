module bootstrap.call_arguments_address;
import bootstrap.ast_storage;
import bootstrap.borrow_storage;
import codec.ir_dataflow;
import bootstrap.call_arguments_types;

struct AddressTailHost {cfn<u32,address,u64> offset;cfn<void,address,u64,u32> append;};
enum AddressSourceKind:u32 { End=0; Position=1; Inactive=2; Other=3; };
enum AddressSourceWalk:u32 { Write=0; DerivedRegion=1; };
struct AddressSourceEntry { AddressSourceKind kind; u32 possible; };
struct AddressSourceHost {
    address context;
    cfn<AddressSourceEntry,address> next;
    cfn<u32,address> projection;
};
u32 impl_walk_address_sources(u32 unavailable, AddressSourceWalk walk, AddressSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.projection);
enum OriginSourceKind:u32 { End=0; Position=1; Inactive=2; External=3; Other=4; };
struct OriginSource { OriginSourceKind kind; u32 layout_matches; };
enum OriginSourceAction:u32 { Direct=0; Project=1; Inactive=2; External=3; Retain=4; Pending=5; };
struct OriginNormalizationHost {
    address context;
    cfn<OriginSource,address> next;
    cfn<void,address,OriginSourceAction> emit;
};
void impl_normalize_address_origin(u32 derived, u32 pending, OriginNormalizationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit);
struct OriginWord { u32 word; u32 initialized; };
enum OriginProjectionResult:u32 { Missing=0; ReadOnly=1; Writable=2; };
struct OriginProjectionHost {
    address context;
    cfn<OriginWord,address,usize> ensures memory(read) selected;
    cfn<u32,address,usize> ensures memory(read) parent_offset;
    cfn<OriginWord,address,usize> ensures memory(read) parent;
    cfn<void,address,usize,u32,u32> emit;
};
OriginProjectionResult impl_project_address_origin(usize selected, usize parent,
    u32 selected_writable, u32 parent_writable, OriginProjectionHost host) on cpu
    requires nonzero(host.selected) requires nonzero(host.parent_offset)
    requires nonzero(host.parent) requires nonzero(host.emit);
enum AddressPositionRoot:u32 { Other=0; Derived=1; Dataset=2; };
enum AddressPositionValue:u32 { Stored=0; Initialized=1; };
struct AddressPositionHost {
    address context;
    cfn<u32,address,usize> ensures memory(read) offset;
    cfn<u32,address,usize> ensures memory(read) initialized;
    cfn<void,address,usize,AddressPositionValue> emit;
    cfn<AddressSourceEntry,address> next;
    cfn<u32,address,usize> resolve;
    cfn<u32,address> same;
    cfn<void,address> accept;
    cfn<u32,address> ensures memory(read) pending;
};
u32 impl_address_position_at(u32 word, usize parts, u32 stored, AddressPositionRoot root,
    AddressPositionHost host) on cpu requires nonzero(host.offset) requires nonzero(host.initialized)
    requires nonzero(host.emit) requires nonzero(host.next) requires nonzero(host.resolve)
    requires nonzero(host.same) requires nonzero(host.accept) requires nonzero(host.pending);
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
enum BorrowedPositionMatch:u32 { Unavailable=0; Equal=1; Different=2; };
struct BorrowedPositionHost {
    address context;
    cfn<AddressSourceEntry,address> next;
    cfn<u32,address,usize> remember;
    cfn<BorrowedPositionMatch,address,usize> compare;
    cfn<void,address,usize> forget;
    cfn<void,address,usize,u32> publish;
};
void impl_borrowed_address_positions(usize fields, BorrowedPositionHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.remember) requires nonzero(host.compare)
    requires nonzero(host.forget) requires nonzero(host.publish);
enum AddressLayoutKind:u32 { End=0; Trusted=1; Parent=2; Relation=3; Unknown=4; };
struct AddressLayoutEntry { AddressLayoutKind kind; u32 fits; };
struct AddressLayoutHost {
    address context;
    cfn<AddressLayoutEntry,address> next;
    cfn<u32,address> validate;
};
u32 impl_address_layout_valid(AddressLayoutHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.validate);
enum AddressOriginRoot:u32 { External=0; Derived=1; Dataset=2; Stored=3; Parameter=4; Resource=5; };
enum AddressOriginQuery:u32 { Storage=0; Symbolic=1; };
enum AddressOriginSource:u32 { End=0; Position=1; Symbolic=2; Relation=3; Other=4; };
struct AddressOriginHost {
    address context;
    cfn<AddressOriginSource,address> next;
    cfn<u32,address> follow;
    cfn<u32,address> symbolic_relation;
    cfn<u32,address> possible;
};
u32 impl_query_address_origin(AddressOriginRoot root, AddressOriginQuery query, AddressOriginHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.follow)
    requires nonzero(host.symbolic_relation) requires nonzero(host.possible);
enum AddressOriginBindingMode:u32 { Substitute=0; Outputs=1; Call=2; };
struct AddressOriginBindingHost {
    address context;
    cfn<u32,address> parameter;
    cfn<void,address> unresolved_parameter;
    cfn<void,address> bind_borrow;
    cfn<void,address> external;
    cfn<void,address> clear_positions;
    cfn<u32,address> index;
    cfn<void,address> unresolved_index;
};
void impl_bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode, AddressOriginBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.unresolved_parameter)
    requires nonzero(host.bind_borrow) requires nonzero(host.external)
    requires nonzero(host.clear_positions) requires nonzero(host.index) requires nonzero(host.unresolved_index);
struct AddressIdentitySources { address records; usize count; u32 present; };
struct AddressIdentityHost {
    address context;
    cfn<address,address,address> bound_address;
    cfn<AddressIdentitySources,address,address> sources;
};
address impl_bind_address_identity_values(address original,address output,
    AddressOriginBindingMode mode, AddressIdentityHost host) on cpu
    requires nonzero(host.bound_address) requires nonzero(host.sources);
struct AddressStorageHost {
    address context;
    cfn<AddressSourceKind,address> next;
    cfn<u32,address> local;
    cfn<void,address,u32> emit;
};
void impl_bind_external_address_storage(AddressStorageHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.local) requires nonzero(host.emit);
struct AddressJoinEntry { u32 equal; u32 storage; };
enum AddressJoinAction:u32 { Keep=0; Unknown=1; Conditional=2; Union=3; };
struct AddressJoinHost {
    address context;
    cfn<void,address,usize> reserve;
    cfn<AddressJoinEntry,address,usize> inspect;
    cfn<void,address,usize,AddressJoinAction> emit;
};
void impl_join_address_identities(usize width, usize left, usize right, u32 conditional, AddressJoinHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.inspect) requires nonzero(host.emit);
struct BorrowJoinHost {
    address context;
    cfn<u32,address,usize> equal;
    cfn<void,address> branch_paths;
    cfn<void,address,usize> restrict_left;
    cfn<void,address,usize> merge_right;
    cfn<void,address,usize> union_right;
};
void impl_join_borrow_components(usize width, u32 conditional, BorrowJoinHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.branch_paths) requires nonzero(host.restrict_left)
    requires nonzero(host.merge_right) requires nonzero(host.union_right);
struct AddressRequirements { u32 writable; u32 initialized; u32 atomic; };
enum AddressViolation:u32 { None=0; Inactive=1; Layout=2; Atomic=3; ReadOnly=4; Uninitialized=5; };
struct AddressRequirementHost {
    address context;
    cfn<AddressSourceKind,address> next;
    cfn<u32,address> valid_layout;
    cfn<u32,address> blink_storage;
    cfn<u32,address> writable;
    cfn<u32,address> initialized;
    cfn<u32,address> possible;
    cfn<u32,address> applies;
};
AddressViolation impl_validate_address_requirements(AddressRequirements required, AddressRequirementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.valid_layout) requires nonzero(host.blink_storage)
    requires nonzero(host.writable) requires nonzero(host.initialized) requires nonzero(host.possible)
    requires nonzero(host.applies);
u32 impl_address_tail(address context,u64 count,u32 size,u32 first,AddressTailHost host) on cpu
 requires nonzero(host.offset) requires nonzero(host.append);
struct ExternalPositionFacts {u32 cpu;u32 explicit_type;u64 arguments;u32 owns;u32 views;u32 empty;u32 present;u32 external;u32 identity;u32 constant;};
enum ExternalPositionNeed:u32 {BadTarget=0;BadArguments=1;Type=2;Owned=3;BadLayout=4;Argument=5;Empty=6;RequireAddress=7;Borrow=8;Requirement=9;BorrowKind=10;Identity=11;KnownBits=12;ConstantIdentity=13;DynamicIdentity=14;Reword=15;Low=16;High=17;ReadyExternal=18;ReadyBorrowed=19;};
struct ExternalPositionStep {Phase cursor;ExternalPositionNeed need;};
ExternalPositionStep impl_external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu;
u32 impl_data_external_sources(u32 pending,address context,cfn<u32,address> next) on cpu requires nonzero(next);
