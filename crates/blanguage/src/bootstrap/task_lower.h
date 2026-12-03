module bootstrap.task_lower;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;

struct TaskText { address data; usize count; };
struct AddressBook { address rows; address names; u32 found; };
struct AddressDefinition { usize index; TaskText name; };
struct CallSite { TaskText target; address input; address result; usize worker; usize selector; };
struct ScanHost {
    Host ir;
    cfn<AddressDefinition,address> definition;
    cfn<CallSite,address> call;
};

enum Kind:u32 { Other=0; Call=1; Scope=2; Pair=3; };
enum Role:u32 { Ordinary=0; Frame=1; ReturnSource=2; Completion=3; };
struct BindHost {
    cfn<u32,address,TaskText> root;
    cfn<u32,address,usize,TaskText> function;
};
struct Instruction { Kind kind; address first; address second; };
struct TaskKey { TaskText worker; address input; address result; TaskText selector; };
enum StartError:u32 { Input=0; Worker=1; Address=2; Result=3; };
struct BoundStart { usize binding; usize worker_argument; usize retained_arguments; };
struct RewriteHost {
    cfn<Instruction,address,usize> inspect;
    cfn<u32,address,address> child;
    cfn<CallSite,address> call;
    cfn<usize,address> count;
    cfn<u32,address,usize,TaskKey,usize> matches;
    cfn<u32,address,TaskKey,TaskText> create;
    cfn<void,address,StartError> error;
    cfn<u32,address,address,usize,BoundStart> start;
};

enum BindingParameter:u32 { Frame=0; Value=1; Reference=2; InOut=3; };
struct PositionHost {
    cfn<BindingParameter,address,usize> parameter;
    cfn<TaskText,address,usize> field;
    cfn<void,address,usize,usize,TaskText> publish;
};

extern "C" u32 bind(address context,u32 root,usize functions,TaskText prefix,BindHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.function);
extern "C" AddressBook collect_addresses(Span code,usize registers,ScanHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.definition) requires nonzero(host.call);
extern "C" void release_addresses(AddressBook book) on cpu;
extern "C" u32 rewrite_block(address block,usize count,address context,AddressBook book,RewriteHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(host.call)
    requires nonzero(host.count) requires nonzero(host.matches) requires nonzero(host.create)
    requires nonzero(host.error) requires nonzero(host.start);
extern "C" void bind_positions(address context,usize fields,usize parameters,usize first,TaskText prefix,PositionHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.field) requires nonzero(host.publish);

struct EntrySpec {
 usize parameters;
 usize fields;
 usize results;
 u32 result_bytes;
 u32 has_result;
 u32 fallible;
 u32 selector;
};
struct EntryParameter { Role role; u32 reference; u32 size; usize components; };
struct EntryField { address ty; u32 offset; usize buffer; };
struct EntryAddress { usize low; usize high; };
struct EntryCall { usize result; usize error; };
enum EntryStatus:u32 { Complete=0; MissingResult=1; MissingCompletion=2; MissingArgument=3; BadAddress=4; BadType=5; Unused=6; };
struct EntryHost {
 cfn<EntryParameter,address,usize> parameter;
 cfn<EntryField,address,usize> field;
 cfn<u32,address,usize,address,u32> valid;
 cfn<EntryAddress,address,EntryField> pointer;
 cfn<void,address,usize,Role,EntryAddress,u32> reference;
 cfn<usize,address,usize,usize,EntryField> load_value;
 cfn<void,address,usize,usize,usize> value;
 cfn<EntryCall,address,u32> call;
 cfn<void,address,usize> raise_error;
 cfn<void,address,usize,usize> store;
 cfn<void,address> selector;
};
extern "C" EntryStatus emit_entry(address context,EntrySpec spec,EntryHost host) on cpu
 requires nonzero(host.parameter) requires nonzero(host.field) requires nonzero(host.valid)
 requires nonzero(host.pointer) requires nonzero(host.reference) requires nonzero(host.load_value)
 requires nonzero(host.value) requires nonzero(host.call) requires nonzero(host.raise_error)
 requires nonzero(host.store) requires nonzero(host.selector);
