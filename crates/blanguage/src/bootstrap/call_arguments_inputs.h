module bootstrap.call_arguments_inputs;
import bootstrap.ast_storage;
import bootstrap.signatures;
import codec.ir_dataflow;
import bootstrap.call_arguments_types;

enum ArgumentKind:u32 {BorrowedData=0;Acceleration=1;Texture=2;Value=3;Dataset=4;Data=5;Scoped=6;OwnedValue=7;OwnedReference=8;Tile=9;Atomic=10;Reference=11;};
enum SourcePhase:u32 { Start=0; Dataset=1; Reference=2; Read=3; Value=4; };
enum SourceNeed:u32 { Texture=0; Dataset=1; ApplicationReference=2; Scoped=3; Atomic=4; Mutable=5; Read=6; Value=7; Done=8; };
enum SourceAction:u32 {
    Acceleration(Optional<Text>)=0; Tile()=1; DatasetReference()=2; ReturnDataset()=3;
    ReturnValue()=4; ReturnRead()=5; MissingDataset()=6; MissingValue()=7;
};
struct SourceFacts { u32 present; u32 continuing; };
SourceNeed impl_lower_source(inout SourcePhase phase, Parameter parameter,SignatureNode source,SourceFacts facts,address context,
    cfn<u32,address,SourceAction> apply) on cpu
    requires nonzero(apply);
struct ArgumentFacts { ArgumentKind kind; u32 owner; u32 scoped_dataset; u32 application_element; u64 sources; };
struct HeldArgument { ArgumentFacts argument; u32 value_borrows; };
enum BuildPhase:u32 { Start=0; Lowered=1; Output=2; Reference=3; };
struct BuildCursor { u64 index; BuildPhase phase; u32 retains; Parameter parameter; HeldArgument argument; };
enum BuildNeed:u32 { CountMismatch=0; Lower=1; PrepareOutput=2; ReadReference=3; Empty=4; Ready=5; Retained=6; };
enum BuildAction:u32 {
    Abandon=0; HoldDataReference=1; HoldReference=2; HoldAtomic=3; HoldValue=4; HoldOwnedValue=5; HoldOwnedReference=6;
    HoldOwnedBorrow=7; HoldData=8; Existing=9; ClearReference=10; Discard=11; Restore=12; After=13;
};
struct BuildHost {
    cfn<Parameter,address,u64> before;
    cfn<HeldArgument,address> append;
    cfn<u32,address,u64> declares_output;
    cfn<void,address,BuildAction,u64> apply;
    cfn<u64,address> held_count;
    cfn<ArgumentFacts,address,u64> held;
};
BuildNeed impl_build_arguments(inout BuildCursor cursor, u64 count, u64 parameters, u32 lowered,
    address context, BuildHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.append) requires nonzero(host.declares_output)
    requires nonzero(host.apply) requires nonzero(host.held_count) requires nonzero(host.held);
enum RetainAction:u32 { Scoped=0; TransferOwned=1; TransferData=2; Reference=3; };
enum RetainEnvironment:u32 { End=0; Scoped=1; Read=2; };
struct RetainHost {
    cfn<ArgumentFacts,address,u64> inspect;
    cfn<CallAccess,address,u64> access;
    cfn<void,address,RetainAction,u64> apply;
    cfn<RetainEnvironment,address> next;
};
u32 impl_retain_arguments(inout u32 collected, u64 count, address context, RetainHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.access) requires nonzero(host.apply) requires nonzero(host.next);
enum CheckPhase:u32 { Start=0; Arguments=1; Place=2; };
enum CheckNeed:u32 { Done=0; Failed=1; Place=2; };
enum CheckAction:u32 {
    OwnedData=0; OwnedResources=1; OwnedResource=2; Invocation=3; MutableResources=4; MutableResource=5;
    Tasks=6; TaskPosition=7; DataSources=8; ResourcePaths=9; FieldResource=10; ReferenceSource=11; PlaceIdentity=12;
    PlaceSource=13; HandleExclusion=14; HandleAvailable=15; Aliases=16;
};
struct CheckInput { ArgumentFacts argument; CallAccess access; };
struct CheckCursor { u64 index; CheckPhase phase; CheckInput input; };
struct CheckResult { u64 count; u32 ok; };
struct CheckHost {
    cfn<CheckInput,address,u64> inspect;
    cfn<CheckResult,address,CheckAction,u64,u64,CallAccess> apply;
};
CheckNeed impl_check_arguments(inout CheckCursor cursor, u64 count, address context, CheckHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.apply);
struct ReadInputFacts {u32 present;u32 bound;u32 place;u32 temporary;u32 owns;u32 storage;u32 writable;u32 kind;u32 owner;u32 application;};
enum ReadInputNeed:u32 {Reference=0;BorrowedData=1;Root=2;IsPlace=3;Temporary=4;Type=5;Place=6;Storage=7;Writable=8;Initialize=9;Borrow=10;Aggregate=11;Application=12;OwnedReference=13;Scoped=14;Resource=15;Empty=16;};
struct ReadInputStep {Phase cursor;ReadInputNeed need;};
Optional<Text> impl_read_input_root(SignatureNode source) on cpu;
ReadInputStep impl_read_input_step(Phase cursor,ReadInputFacts facts) on cpu;
struct MutableInputFacts {u32 present;u32 place;u32 dataset;u32 owns;u32 continuing;};
enum MutableInputNeed:u32 {Reference=0;Borrowed=1;IsPlace=2;Place=3;Dataset=4;Application=5;Owns=6;Plain=7;Owned=8;Evaluate=9;Returned=10;Empty=11;};
struct MutableInputStep {Phase cursor;MutableInputNeed need;};
MutableInputStep impl_mutable_input_step(Phase cursor,MutableInputFacts facts) on cpu;
enum MutableValueNeed:u32 {HoldData=0;BorrowData=1;Scoped=2;BindOwner=3;OwnerPlace=4;HoldOwner=5;Reference=6;Invalid=7;};
struct MutableValueStep {Phase cursor;MutableValueNeed need;};
MutableValueStep impl_mutable_value_step(Phase cursor,u32 kind) on cpu;
struct OwnedInputFacts {u32 application;u32 borrowed;u32 available;CallAccess access;};
enum OwnedInputNeed:u32 {Application=0;Model=1;Borrowed=2;Prepare=3;Available=4;Unavailable=5;Load=6;Reference=7;};
struct OwnedInputStep {Phase cursor;OwnedInputNeed need;u32 reading;};
OwnedInputStep impl_owned_input_step(Phase cursor,OwnedInputFacts facts) on cpu;
enum ReferenceKind:u32 { Other=0; Reference=1; Local=2; Element=3; Application=4; View=5; Indexed=6; };
enum CallReferenceForm:u32 {
    BadAtomic=0; BadStorage=1; Reference=2; Local=3; Element=4; Application=5; View=6;
    IndexedReference=7; IndexedLocal=8; IndexedElement=9; IndexedApplication=10; IndexedView=11;
};
struct CallReferencePlan { CallReferenceForm form; u32 reading; u32 writing; };
CallReferencePlan impl_plan_call_reference(ReferenceKind kind,ReferenceKind base,u32 atomic,CallAccess access) on cpu;
enum CCallArgument:u32 { Other=0; Value=1; Reference=2; Scoped=3; Atomic=4; };
struct CCallParameter { CCallArgument kind; CallAccess access; u32 reference; };
struct CCallInput { u64 count; u32 cpu; u32 never_returns; u32 contract; };
struct CCallCounts { u64 written; u64 held; };
struct CCallCursor { u64 next; u64 written; u64 held; u32 phase; CallAccess access; };
enum CCallNeed:u32 {
    BadTarget=0; Invalid=1; Failed=2; Reference=3; Prove=4; Memory=5;
    Guards=6; Assign=7; Finish=8; Stop=9; Complete=10;
};
struct CCallRequest { CCallNeed need; u64 index; CallAccess access; u32 reading; };
struct CCallHost {
    cfn<void,address> begin;
    cfn<CCallParameter,address,u64> inspect;
    cfn<CCallArgument,address> hold;
    cfn<void,address> materialize;
    cfn<u32,address,u64> append_value;
    cfn<void,address,u64,u32> append_reference;
    NativeEmitter code;
    usize payload_offset;
    cfn<usize,address> result_count;
    cfn<u8,address,usize> result_scalar;
    cfn<void,address,usize> result_register;
    cfn<void,address,address> take_call;
    cfn<CCallCounts,address> returned;
    cfn<void,address> take_output;
    cfn<void,address> all_guards;
    cfn<u32,address> forget;
    cfn<void,address> initialize;
};
CCallRequest impl_invoke_c_call(inout CCallCursor cursor,CCallInput input,u32 declared,CCallHost host) on cpu
    requires nonzero(host.begin) requires nonzero(host.inspect) requires nonzero(host.hold)
    requires nonzero(host.materialize) requires nonzero(host.append_value) requires nonzero(host.append_reference)
    requires nonzero(host.code.reg) requires nonzero(host.code.emit) requires nonzero(host.take_call)
    requires nonzero(host.result_count) requires nonzero(host.result_scalar)
    requires nonzero(host.result_register) requires nonzero(host.returned)
    requires nonzero(host.take_output) requires nonzero(host.all_guards) requires nonzero(host.forget)
    requires nonzero(host.initialize);
enum NativeReferenceForm:u32 { Empty=0; Whole=1; Parts=2; Words=3; };
NativeReferenceForm impl_plan_native_reference(u32 layout,u32 components) on cpu;
enum ContiguousForm:u32 { Physical=0; Assumed=1; True=2; };
ContiguousForm impl_plan_contiguous(u32 symbolic,u64 components) on cpu;
struct ReferenceOffset { u32 word; u32 offset; };
u32 impl_physical_contiguous(u32 first,u32 alignment,u64 count,address context,cfn<ReferenceOffset,address> next) on cpu
 requires nonzero(alignment) requires nonzero(next);
struct FunctionValueFacts {u32 cpu;u32 present;u32 signature;u32 nonzero;u32 contracts;};
enum FunctionValueNeed:u32 {BadTarget=0;Lower=1;Empty=2;Kind=3;BadKind=4;Nonzero=5;Zero=6;Signature=7;Arguments=8;Contracts=9;ReadyPlain=10;ReadyContract=11;};
struct FunctionValueStep {Phase cursor;FunctionValueNeed need;};
FunctionValueStep impl_function_value_step(Phase cursor,FunctionValueFacts facts) on cpu;
struct TakeAddressFacts {u32 cpu;u64 arguments;u32 present;u32 owns;u32 views;u32 empty;u32 writable;u32 storage;};
enum TakeAddressNeed:u32 {BadTarget=0;BadCount=1;Place=2;Empty=3;Layout=4;BadLayout=5;Origin=6;Reference=7;Register=8;Storage=9;LocalOrigin=10;ReferenceIdentity=11;CopyOrigin=12;Tail=13;StorageIdentity=14;Emit=15;Complete=16;};
struct TakeAddressStep {Phase cursor;TakeAddressNeed need;CallAccess access;};
TakeAddressStep impl_take_address_step(Phase cursor,TakeAddressFacts facts) on cpu;
struct DatasetWriteRegion {
    u32 word;
    u32 bytes;
};
struct DatasetWriteHost {
    cfn<usize,address,usize> select;
    cfn<DatasetWriteRegion,address> next;
    cfn<usize,address> field;
    cfn<usize,address,usize,u32> offset;
    cfn<void,address,usize,u32> emit;
};
void impl_lower_call_dataset_writes(address context, usize arguments, DatasetWriteHost host) on cpu
    requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.field)
    requires nonzero(host.offset) requires nonzero(host.emit);
