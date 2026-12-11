module bootstrap.type_reference;
import codec.builtin_type;
import bootstrap.ast_storage;
import bootstrap.names;
import bootstrap.source_bind;

struct Reference {
    BuiltinKind kind; u32 wrappers; u32 resource; u32 pending_count; u64 arguments; NameBytes name;
    Optional<u32> known_count;
};
struct SelectedRecord { SignatureNode node; NameBytes name; address declaration; };
enum RecordSelection:u32 { Missing()=0; Selected(SelectedRecord)=1; };
struct Argument { address reference; u32 wrappers; u64 arguments; Optional<u32> literal; };
struct Node { address input; address output; };
struct ValueRequest { Node node; u64 index; };
enum Need:u32 { Done()=0; Failed()=1; Function(Node)=2; Value(ValueRequest)=3; Count(address)=4; };
struct Host {
    BoundTypeLayout layout;
    cfn<void,address,Optional<u32>> put_count;
    cfn<Reference,address> describe;
    cfn<void,Node> resource;
    cfn<RecordSelection,address,address> record;
    cfn<Argument,address,u64> argument;
    cfn<address,address> append_type;
    cfn<void,address,u32> append_value;
    cfn<bool,address,address,address> append_release;
    cfn<void,address,u32,NameBytes> fail;
    cfn<void,Node,NameBytes> finish;
};

extern "C" void reference_start(address stack,Node node,Reference source) on cpu;
extern "C" Need reference_advance(address stack,address context,address root_record,Optional<u32> resolved,Host host) on cpu
    requires nonzero(host.put_count) requires nonzero(host.describe) requires nonzero(host.resource) requires nonzero(host.record)
    requires nonzero(host.argument) requires nonzero(host.append_type) requires nonzero(host.append_value) requires nonzero(host.append_release)
    requires nonzero(host.fail) requires nonzero(host.finish);

struct ContractPath { u64 index; u64 count; };
enum PathAction:u32 {
    Layout=0; Specialize=1; Builtin=2; Length=3; Variant=4; Failed=5;
};
struct PathInput { BuiltinKind kind; u32 wrappers; u32 builtin; NameBytes type_name; NameBytes field; };
extern "C" bool contract_path_start(BuiltinKind kind,u32 wrappers,u64 remaining,
    address error_context,cfn<void,address,u32,NameBytes> fail) on cpu requires nonzero(fail);
extern "C" PathAction contract_path_next(address path,PathInput input,address context,
    cfn<u32,address,address> record,address selected,address error_context,
    cfn<void,address,u32,NameBytes> fail) on cpu requires nonzero(record) requires nonzero(fail);
extern "C" bool contract_path_bindings(usize types,usize values,address context,
    cfn<u32,address,usize> add_type,cfn<u32,address,usize> add_value,
    address error_context,cfn<void,address,u32,NameBytes> fail) on cpu
    requires nonzero(add_type) requires nonzero(add_value) requires nonzero(fail);
