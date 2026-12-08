module bootstrap.type_reference;
import codec.builtin_type;
import bootstrap.ast_storage;
import bootstrap.source_bind;

struct Name { address bytes; u64 length; };
struct Reference {
    BuiltinKind kind; u32 wrappers; u32 resource; u32 pending_count; u64 arguments; Name name;
    Optional<u32> known_count;
};
struct SelectedRecord { SignatureNode node; Name name; address declaration; };
enum RecordSelection:u32 { Missing()=0; Selected(SelectedRecord)=1; };
struct Argument { address reference; u32 wrappers; u64 arguments; Optional<u32> literal; };
enum Code:u32 { Owned=224; Void=228; Ordinary=232; Array=238; Result=269; };
enum Problem:u32 { Arity=0; Type=1; ReleaseType=2; ReleaseForm=3; };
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
    cfn<void,address,Code,Problem,u64,u64,Name> fail;
    cfn<void,Node,Name> finish;
};

extern "C" void reference_start(address stack,Node node,Reference source) on cpu;
extern "C" Need reference_advance(address stack,address context,address root_record,Optional<u32> resolved,Host host) on cpu
    requires nonzero(host.put_count) requires nonzero(host.describe) requires nonzero(host.resource) requires nonzero(host.record)
    requires nonzero(host.argument) requires nonzero(host.append_type) requires nonzero(host.append_value) requires nonzero(host.append_release)
    requires nonzero(host.fail) requires nonzero(host.finish);

enum PathStart:u32 { Bind=0; FunctionNumeric=1; FunctionField=2; };
struct ContractPath { u64 index; u64 count; };
enum PathAction:u32 {
    Layout=0; Specialize=1; Builtin=2; Length=3; Variant=4; LengthTail=5; VariantTail=6;
    MissingType=7; MissingField=8; RecordNumeric=9;
};
struct PathInput { BuiltinKind kind; u32 wrappers; u32 builtin; Name field; };
extern "C" PathStart contract_path_start(BuiltinKind kind,u32 wrappers,u64 remaining) on cpu;
extern "C" PathAction contract_path_next(address path,PathInput input,address context,
    cfn<u32,address,address> record,address selected) on cpu requires nonzero(record);

enum BindingResult:u32 { Complete=0; Type=1; Value=2; };
struct BindingHost {
    address context;
    cfn<u32,address,usize> add_type;
    cfn<u32,address,usize> add_value;
};
extern "C" BindingResult contract_path_bindings(usize types,usize values,BindingHost host) on cpu
    requires nonzero(host.add_type) requires nonzero(host.add_value);
