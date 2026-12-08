module bootstrap.c_function;
import bootstrap.signatures;
import bootstrap.ast_storage;
import codec.value_format;

enum Access:u32 { Value=0; Read=1; Write=2; InOut=3; Atomic=4; };
struct Text { address bytes; u64 length; };
struct Type { address reference; Text name; u64 arguments; u32 wrappers; u32 decorations; };
struct Layout { u32 dataset; u32 owned; u32 views; u32 empty; };
enum Problem:u32 { MissingResult=0; TypeArgument=1; Position=2; Resource=3; EmptyOrView=4; };
enum BindingNeed:u32 { Done()=0; Result()=1; Parameter()=2; Failed(Problem)=3; };
struct FunctionSource { address nodes; address declaration; };
struct SelectedType { TypeRef node; bootstrap.ast_storage::Span span; };
struct BindingCursor {
    address source; address current; u64 count; u64 index; u32 access; u32 mode; u32 stage;
    FunctionSource declaration; SelectedType selected;
};
enum SignatureNeed:u32 { Done()=0; Parameter()=1; Result()=2; ResultName()=3; Failed(Problem)=4; };
struct ResultShape { Text name; u64 arguments; u32 wrappers; u32 decorations; u32 declaration; };
struct SignatureCursor {
    u64 count; u64 index; Layout layout; u32 access; u32 stage; u32 never;
    FunctionSource declaration; SelectedType selected;
};
struct SignatureHost {
    cfn<void,address> append_value;
    cfn<void,address,u32> append_reference;
    cfn<void,address> use_result;
};
extern "C" BindingCursor reference_start(address source,u64 count) on cpu;
extern "C" BindingCursor declaration_start(SignatureNode source) on cpu;
extern "C" BindingNeed binding_step(inout BindingCursor cursor,cfn<Type,address,u64> argument) on cpu
    requires nonzero(argument);
extern "C" bool ordinary_declaration_source(Type source,codec.value_format::Host types) on cpu
    requires nonzero(types.type_name) requires nonzero(types.argument);
extern "C" SignatureCursor signature_start(u64 count,address source) on cpu;
extern "C" SignatureNeed signature_step(inout SignatureCursor cursor,ResultShape result,address context,SignatureHost host) on cpu
    requires nonzero(host.append_value) requires nonzero(host.append_reference)
    requires nonzero(host.use_result);

struct NamedCursor {u32 phase;};
struct NamedFacts {u32 present;u32 c_abi;};
enum NamedNeed:u32 {Resolve=0;Unknown=1;CAbi=2;InvalidAbi=3;Arguments=4;Instance=5;Bind=6;Complete=7;};
struct NamedStep {NamedCursor cursor;NamedNeed need;};
extern "C" NamedStep named_reference_step(NamedCursor cursor,NamedFacts facts) on cpu;
struct ReferenceContract {u32 present;u32 kind;u32 predicate;address name;address condition;};
struct ReferenceCondition {u32 kind;address name;address left;address right;};
struct ReferenceHost {
 cfn<ReferenceContract,address> next;
 cfn<void,address> append;
 cfn<Text,address,u64> parameter;
 cfn<Text,address> name;
 cfn<void,address,Text,u64> rename;
 cfn<ReferenceCondition,address> condition;
};
extern "C" void reference_contracts(address context,u64 parameters,ReferenceHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.append) requires nonzero(host.parameter)
 requires nonzero(host.name) requires nonzero(host.rename) requires nonzero(host.condition);
struct AddressCursor {u32 phase;};
struct AddressFacts {u32 cpu;u32 application;u32 external;u32 declaration;};
enum AddressNeed:u32 {BadTarget=0;Application=1;Signature=2;ExternalKind=3;ExternalTarget=4;NativeTarget=5;Emit=7;Declaration=8;Reference=9;Complete=10;};
struct AddressStep {AddressCursor cursor;AddressNeed need;};
extern "C" AddressStep address_value_step(AddressCursor cursor,AddressFacts facts) on cpu;
