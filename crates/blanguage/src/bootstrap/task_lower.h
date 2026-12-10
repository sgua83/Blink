module bootstrap.task_lower;
import bootstrap.ir_rewrite;
import bootstrap.ir_pipeline;
import bootstrap.stage_fusion;
import bootstrap.stage_fusion_state;
import codec.ir_dataflow;
import bootstrap.call_execution;

struct TaskText { address data; usize count; };
struct AddressBook { address rows; u32 found; };
enum Role:u32 { Ordinary=0; Frame=1; ReturnSource=2; Completion=3; };
struct BindBody { Span code; usize registers; };
struct BindHost {
    Host ir;
    cfn<BindBody,address,usize> body;
    cfn<u32,address,usize,Span,TaskText,address,AddressBook> rewrite;
    cfn<void,address,TaskText,usize> publish;
};
struct TaskKey { TaskText worker; address input; address result; TaskText selector; };
enum StartError:u32 { Input=0; Worker=1; Address=2; Result=3; };
struct CreatedTask { usize entry; usize type_index; u32 status; };
struct StartRewrite {
 TaskText symbol; usize entry_reg; usize type_reg;
 usize worker_argument; usize retained_arguments; u8 entry_scalar; u8 type_scalar;
};
struct RewriteHost {
    Host ir;
    cfn<Span,address> block;
    cfn<InstructionStorage,address> storage;
    cfn<SelectionTail,address,usize> detach;
    cfn<void,address,address> keep;
    cfn<void,SelectionTail> release;
    cfn<u32,address,address> same_type;
    cfn<CreatedTask,address,TaskKey> create;
    cfn<void,address,StartError> error;
    cfn<usize,address,u8> reg;
    cfn<void,address,usize,TaskText> entry_address;
    cfn<void,address,address> emit;
    address instruction;
    cfn<void,address,address,StartRewrite> start;
};

extern "C" u32 bind(address context,u32 root,usize functions,TaskText prefix,BindHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.body) requires nonzero(host.rewrite)
    requires nonzero(host.publish);
extern "C" u32 rewrite_block(address block,Span original,address context,AddressBook book,TaskText symbol,address bindings,RewriteHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block) requires nonzero(host.storage)
    requires nonzero(host.detach) requires nonzero(host.keep) requires nonzero(host.release)
    requires nonzero(host.same_type) requires nonzero(host.create)
    requires nonzero(host.error) requires nonzero(host.reg) requires nonzero(host.entry_address)
    requires nonzero(host.emit) requires nonzero(host.start);
struct EntrySpec {
 usize parameters;
 usize inputs;
 usize outputs;
 Node result;
 Node pointer;
 usize first_type;
 u32 fallible;
};
struct EntryNames { TaskText frame; TaskText return_source; TaskText completion; TaskText owned_position; TaskText worker; TaskText selector; };
struct EntryParameter { Node type; CallAccess access; u32 reference; };
struct EntrySlot { address ty; TaskText name; u32 offset; };
struct EntryAddress { usize low; usize high; };
enum EntryStatus:u32 { Complete=0; MissingResult=1; MissingCompletion=2; MissingArgument=3; BadAddress=4; BadType=5; Unused=6; };
struct EntryHost {
 Host ir;
 cfn<EntryParameter,address,usize> parameter;
 cfn<EntrySlot,address,u32,usize> field;
 cfn<u32,address,usize,address,u32> valid;
 cfn<void,address,usize,usize,TaskText> publish_position;
};
struct EntryCreate { usize owner; EntryStatus status; };
struct EntryProduct { Span code; Span registers; Span inputs; Node parameter; };
extern "C" EntryCreate emit_entry(address context,EntrySpec spec,EntryNames names,EntryHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.parameter) requires nonzero(host.field) requires nonzero(host.valid)
 requires nonzero(host.publish_position);
extern "C" EntryProduct view_entry(usize owner) on cpu;
extern "C" View inspect_entry(Node node) on cpu;
extern "C" void release_entry(usize owner) on cpu;
