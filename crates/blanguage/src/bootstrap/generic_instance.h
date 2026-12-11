module bootstrap.generic_instance;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.instance_domain;
import bootstrap.names;
import bootstrap.generic_match;
import bootstrap.generic_specialize;

enum InstanceChecks:u32 { None=0; Interface=1; CAbiAndInterface=2; };
struct BoundArgument { address value; u32 wrapped; };
struct InstanceProduct { InstanceName key; address name; address bindings; };
struct BindResult {
    InstanceChecks checks;
    u32 declarations;
    Optional<u64> nonzero_contract;
    NameBytes nonzero_name;
};

struct ValueSlice { address data; u64 count; };
struct FamilyQuery { u64 index; address actual; };
struct SemanticQuery { SemanticInfo semantic; u32 unit; };
enum SpecializationStep:u32 {
    ExplicitType(SemanticQuery)=0;
    ExplicitDataset(SemanticInfo)=1;
    FamilyCurrent(u64)=2;
    FamilyActual(FamilyQuery)=3;
    ExplicitValue(u64)=4;
    ActualType(SemanticQuery)=5;
    ChildType(SemanticQuery)=6;
    Instantiate(ValueSlice)=7;
    Failed(Failure)=8;
    SourceArgument(u64)=9;
};
enum SpecializationReply:u32 {
    None()=0;
    Scalar(u32)=1;
    Actual(TypeInfo)=2;
    Child(TypeInfo)=3;
};

extern "C" address specialization_start(SignatureNode function,u64 actual_count,Optional<u64> explicit_count) on cpu;
extern "C" void specialization_drop(address handle) on cpu;
extern "C" SpecializationStep specialization_advance(
    address handle,SpecializationReply reply,Host host,address context,RecordNames names) on cpu
    requires nonzero(host.actual) requires nonzero(host.explicit_argument)
    requires nonzero(host.same_type) requires nonzero(host.keep_type) requires nonzero(host.push_type)
    requires nonzero(host.child) requires nonzero(host.element) requires nonzero(host.view)
    requires nonzero(host.dataset_syntax) requires nonzero(host.cfn_slot) requires nonzero(host.track_record_name)
    requires nonzero(names.directory.visible);
extern "C" BindResult bind_instance(SignatureNode function,u32 tracking,InstanceProduct product,
    cfn<BoundArgument,address> take_type,cfn<void,address> release_type,cfn<bool,address,NameBytes> append) on cpu
    requires nonzero(product.key.type_name) requires nonzero(take_type)
    requires nonzero(release_type) requires nonzero(append);
extern "C" bool is_open(StorageView type_storage,Slice types,StorageView value_storage,Slice values) on cpu;
