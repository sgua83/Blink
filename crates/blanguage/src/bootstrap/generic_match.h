module bootstrap.generic_match;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.instance_domain;
import bootstrap.declarations;
import bootstrap.names;

// These descriptors borrow the original Ty/TypeName and sealed source storage.
struct TypeInfo {
    address value; NameBytes name; u64 arguments; address values;
    u64 value_count; u64 parameters; u32 flags;
};
struct SemanticInfo {
    address value; NameBytes name; u64 arguments; u32 flags; u32 never;
};
struct ActualArgument { TypeInfo ty; Optional<u32> count; u32 ready; };
struct CfnSlot { SemanticInfo ty; u32 access; };
enum Problem:u32 {
    GenericArguments=0; TypePosition=1; TypeWrapped=2; ExplicitFamily=3;
    Resource=4; MissingType=5; ConstShape=6; RepeatCount=7; MissingValue=8;
    ValueDomain=9; ViewExpected=10; TypeParameterArguments=11; InferredFamily=12;
    TypeMismatch=13; CfnType=14; CfnArity=15; CfnTypeArgument=16; CfnAccess=17;
    CfnPosition=18; ResultType=19; ResultTypeArgument=20; ArrayType=21;
    ArrayElement=22; ArrayArity=23; RecordType=24; RecordTypeArgument=25;
    DatasetCount=26; CfnValue=27; CfnValueArity=28; ResultValue=29;
    ArrayValue=30; ArrayCount=31; RecordValue=32; RecordConstConflict=33; UnknownRecordType=34; UnknownRecordValue=35;
};
enum MatchMode:u32 { Type=0; Value=1; };
enum Need:u32 {
    Done=0; TypeChild=1; ValueChild=2; ExplicitType=3; ExplicitDataset=4;
    FamilyCurrent=5; FamilyActual=6; ExplicitValue=7; ActualType=8;
    ChildType=9; Instantiate=11; Failed=12; SourceArgument=13;
};
struct Failure {
    Problem problem; NameBytes name; address actual; u32 first; u32 second;
};
struct CursorBuffer { address data; u64 count; u64 capacity; };
struct WalkState {
    CursorBuffer matches;
    CursorBuffer values;
    Failure failure;
    u32 has_type;
};
// Native operations only borrow original metadata or mutate the original result
// containers. World queries return through Need after this B call has ended.
struct Host {
    cfn<ActualArgument,address,u64> actual;
    cfn<SemanticInfo,address,u64> explicit_argument;
    cfn<bool,address,address> same_type;
    cfn<void,address,address> keep_type;
    cfn<void,address> push_type;
    cfn<TypeInfo,address,u64> child;
    cfn<TypeInfo,address> element;
    cfn<TypeInfo,address> view;
    cfn<SemanticInfo,address> dataset_syntax;
    cfn<CfnSlot,address,u64> cfn_slot;
    cfn<void,address,NameBytes> track_record_name;
};
struct SpecializeCursor {
    SignatureNode function; u32 phase; u64 actual_count;
    Optional<u64> explicit_count; u32 explicit_types; u64 first_value;
    u64 index; u64 position; NameBytes name; Optional<u32> inferred;
    u32 scalar; u32 unit; SemanticInfo semantic;
    u64 next; TypeInfo next_actual;
};
struct MatchCursor {
    MatchMode mode; u32 phase; u64 offset;
    TypeInfo actual; NameBytes name; u64 index; u64 position;
    Optional<u32> inferred; u32 scalar; u32 unit; u32 known;
    u64 next; TypeInfo next_actual; SemanticInfo semantic; u32 next_known;
};
struct RecordDirectory { address catalog; cfn<u32,address> visible; };
struct RecordNames {
    RecordDirectory directory;
    NameBytes module_name;
    NameRows imports;
    u32 tracking;
};

extern "C" WalkState walk_state_start() on cpu;
extern "C" void walk_state_drop(address state) on cpu;
extern "C" Need record_failure(address state,Problem problem,NameBytes name,address actual,u32 first,u32 second) on cpu;
extern "C" void push_match(address state,MatchCursor cursor) on cpu;
extern "C" void push_value(address state,u32 value) on cpu;
extern "C" MatchCursor match_start(MatchMode mode,u64 offset,TypeInfo actual,
    u64 index,NameBytes name,Optional<u32> inferred,u32 known) on cpu;
extern "C" Need step_active_match(address root,address state,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.same_type) requires nonzero(host.keep_type) requires nonzero(host.child)
    requires nonzero(host.element) requires nonzero(host.view) requires nonzero(host.dataset_syntax)
    requires nonzero(host.cfn_slot) requires nonzero(host.track_record_name)
    requires nonzero(names.directory.visible);
