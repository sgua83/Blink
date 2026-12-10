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

extern "C" Need walk_specialization(address root,address state,Host host,address context,RecordNames names) on cpu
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
