module bootstrap.function_body_lifecycle;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.function_body_types;

enum CheckedDispatch:u32 { Constant=0; Native=1; Body=2; };
extern "C" CheckedDispatch impl_checked_dispatch(SignatureNode declaration) on cpu;
enum CheckedProgramNeed:u32 { Program=0; Prefixes=1; Builder=2; };
struct CheckedProgramStep { u32 phase; CheckedProgramNeed need; };
extern "C" CheckedProgramStep impl_checked_program_step(u32 phase) on cpu;
extern "C" void impl_checked_prefixes(SignatureNode declaration,address context,
    cfn<u32,address,PrefixPredicate,bootstrap.ast_storage::Span> bind) on cpu requires nonzero(bind);
enum CheckedBodyNeed:u32 {
    Context=0; Views=1; Parameters=2; Result=3; Layout=4; ReturnInputs=5; Body=6; Finish=7;
};
struct CheckedBodyStep { u32 phase; CheckedBodyNeed need; };
struct CheckedBodyFacts { u32 application; u32 never; address result_name; u64 result_length; };
extern "C" CheckedBodyStep impl_checked_body_step(u32 phase,CheckedBodyFacts facts) on cpu;
enum CheckedFinishNeed:u32 {
    NormalizeReturn=0; InspectWritten=1; NormalizeWritten=2; Outputs=3; Canonical=4; Publish=5;
};
struct CheckedFinishStep { u32 phase; CheckedFinishNeed need; usize index; };
extern "C" CheckedFinishStep impl_checked_finish_step(u32 phase,usize index,u32 returned,
    usize written,u32 present) on cpu;
enum BeginNeed:u32 {Void=0;Never=1;Type=2;InvalidOwned=3;Shape=4;Dataset=5;Value=6;Early=7;InvalidCooperative=8;Slot=9;Initial=10;Inputs=11;Context=12;Complete=13;};
struct BeginStep {Cursor cursor;BeginNeed need;};
struct BeginFacts {u32 void_name;u32 dataset;u32 tile;u32 view;u32 never;u32 owns;u32 value_function;u32 cpu;u32 cooperative;u32 early;u32 layout_ready;u64 scalars;};
enum SequenceNeed:u32 {StartNext=0;StartStop=1;Statement=2;After=3;Complete=4;};
struct SequenceStep {Cursor cursor;SequenceNeed need;};
enum FinishNeed:u32 {
 InvalidNever=0;MissingEmpty=1;MissingReturn=2;ImplicitReturn=3;Context=4;Code=5;Initial=10;First=11;NoExit=12;FirstModel=13;Slot=14;Registers=15;EmptyRegisters=16;Written=17;BindFirst=18;NextExit=19;BindOther=20;MergePath=21;JoinResult=22;MergeBorrowed=23;RebindWritten=24;Snapshot=25;OutputStorage=26;NextModel=27;Dataset=28;Parameter=29;Place=30;Guards=31;DirectGuards=32;Ownership=33;Guard=34;Initialization=35;Value=36;Owned=37;InvalidModel=38;Insert=39;RebindResult=40;Publish=41;Complete=42;
};
struct FinishStep {Cursor cursor;FinishNeed need;};
struct FinishFacts {
 u32 expected;u32 continuing;u32 empty;u32 scoped;u32 present;u32 result;u32 other_result;u32 return_consumer;u32 model;u32 declared;u32 owns;u32 top;u32 cpu;u32 active;
 u64 slots;u64 scalars;u64 guards;
};
struct WrittenItem {u32 present;u32 kind;u64 fields;};
struct WrittenHost {cfn<WrittenItem,address> next;cfn<void,address,u64> allocate;cfn<void,address> finish;};
extern "C" Cursor impl_start() on cpu;
extern "C" BeginStep impl_begin_step(Cursor state,BeginFacts facts) on cpu;
extern "C" SequenceStep impl_sequence_step(Cursor state,u64 count,u32 possible,u32 continuing) on cpu;
extern "C" FinishStep impl_finish_step(Cursor state,FinishFacts facts) on cpu;
extern "C" u32 impl_allocate_written(address context,WrittenHost host) on cpu
 requires nonzero(host.next) requires nonzero(host.allocate) requires nonzero(host.finish);
extern "C" u64 impl_parameter(u64 count,address context,cfn<u32,address,u64> equal) on cpu requires nonzero(equal);
struct BranchCursor { u32 phase; };
struct BranchFacts { u32 truth; u32 outer_control; u32 condition_uniform; u32 yes_live; u32 no_live; };
enum BranchNeed:u32 { KnownYes=0; KnownNo=1; DynamicYes=2; DynamicNo=3; OnlyYes=4; OnlyNo=5; Both=6; Neither=7; Complete=8; };
struct BranchStep { BranchCursor cursor; BranchNeed need; u32 uniform; };
extern "C" BranchStep impl_branch_step(BranchCursor cursor,BranchFacts facts) on cpu;
struct SelectionMergeInput {u32 truth;u32 yes_live;u32 no_live;u32 returns;u32 uniform;};
struct SelectionWriteFacts {u32 present;u32 occupied;u32 stored;u32 value;};
enum SelectionMergeAction:u32 {
 RememberYes=0;RememberNo=1;Initialize=2;Split=3;BeginRegions=4;Region=5;InsertWrite=6;JoinWrite=7;ClearWrite=8;EndRegions=9;
 Environment=10;YesEffects=11;MergeEffects=12;YesPath=13;NoPath=14;EitherPath=15;ImpossiblePath=16;SelectExits=17;
 YesFlow=18;NoFlow=19;UnionFlow=20;RestoreInit=21;NoEnvironment=22;JoinEnvironment=23;Control=24;PrepareOwners=25;BeginOwners=26;HoldOwner=27;EndOwners=28;
};
struct SelectionMergeHost {
 address context;cfn<u32,address> next_region;cfn<SelectionWriteFacts,address> next_write;
 cfn<u32,address,u32> owner_possible;cfn<u32,address> next_owner;cfn<void,address,SelectionMergeAction,u32> action;
};
extern "C" void impl_selection_merge(SelectionMergeInput input,SelectionMergeHost host) on cpu
 requires nonzero(host.next_region) requires nonzero(host.next_write) requires nonzero(host.owner_possible) requires nonzero(host.next_owner) requires nonzero(host.action);
struct SelectionCursor {u32 phase;};
struct SelectionFacts {u32 continuing;u32 present;u32 other;u32 outer;u32 condition;};
enum SelectionNeed:u32 {Prepare=0;Modified=1;EnterYes=2;Yes=3;Missing=4;EnterNo=5;No=6;Same=7;Finish=8;};
struct SelectionStep {SelectionCursor cursor;SelectionNeed need;u32 uniform;};
extern "C" SelectionStep impl_selection_step(SelectionCursor cursor,SelectionFacts facts) on cpu;
struct OwnerName {address data;u64 length;};
struct OwnerBinding {u32 may_own;u32 reference;};
struct OwnerScanHost {
 address context;
 cfn<OwnerName,address> next_binding;
 cfn<u32,address> original;
 cfn<OwnerBinding,address> describe;
};
enum OwnerSource:u32 {End=0;Different=1;Overlap=2;};
struct OwnerEvidenceHost {
 address context;
 cfn<u32,address> append_resource;
 cfn<u32,address> restrict;
 cfn<OwnerSource,address> next_source;
};
struct OwnerNamesHost {
 address context;
 cfn<OwnerName,address,u64> name;
 cfn<void,address,u64,u64> exchange;
 cfn<void,address,u64> take;
};
extern "C" void impl_next_owner_candidate(OwnerScanHost host) on cpu
 requires nonzero(host.next_binding) requires nonzero(host.original) requires nonzero(host.describe);
extern "C" u32 impl_retain_owner(OwnerEvidenceHost host) on cpu
 requires nonzero(host.append_resource) requires nonzero(host.restrict) requires nonzero(host.next_source);
extern "C" void impl_move_owners(u64 count,OwnerNamesHost host) on cpu
 requires nonzero(host.name) requires nonzero(host.exchange) requires nonzero(host.take);
enum LexicalNeed:u32 {Enter=0;Statement=1;After=2;Finish=3;Release=4;Retain=5;Complete=6;};
struct LexicalStep {Cursor cursor;LexicalNeed need;};
extern "C" LexicalStep impl_lexical_block_step(Cursor cursor,u64 count,u32 continuing) on cpu;
struct SourceStatementFacts {u32 present;u32 entry;};
enum SourceStatementNeed:u32 {Bind=0;Declare=1;Let=2;Assign=3;Expression=4;Condition=5;RequireBool=6;Conditional=7;InitialLoop=8;While=9;For=10;LoopControl=11;Match=12;Return=13;Parallel=14;Entry=15;BadPhase=16;Seek=17;Complete=18;};
struct SourceStatementStep {LocalCursor cursor;SourceStatementNeed need;Text name;Text operation;u64 first;u64 second;Slice body;Slice other;u32 present;};
extern "C" SourceStatementStep impl_source_statement_step(LocalCursor cursor,SignatureNode source,SourceStatementFacts facts) on cpu;
struct RecursiveModelCall {SeekName function;usize memory;address arguments;};
struct RecursiveNativeCall {u32 defined;SeekName function;u32 memory_present;usize memory;address regs;usize count;};
struct RecursiveValue {address node;usize count;};
struct RecursiveDomain {address original;u32 kind;address origin;u32 origin_kind;};
struct RecursiveHost {
 cfn<RecursiveModelCall,address,usize> model;
 cfn<void,address,address> calls;
 cfn<RecursiveValue,address,usize> exit;
 cfn<usize,address,usize> reg;
 cfn<void,address,address,address,usize> domains;
 cfn<u32,address,usize,address> contains_domain;
 cfn<address,address,address,usize> origin;
 cfn<u32,address,address> same_origin;
 cfn<void,address,address> apply;
 cfn<void,address,usize,address> mark_domain;
};
extern "C" void impl_recursive_ranges(address context,SeekName function,usize models,usize exits,RecursiveHost host) on cpu
 requires nonzero(host.model) requires nonzero(host.calls)
 requires nonzero(host.exit) requires nonzero(host.reg)
 requires nonzero(host.domains) requires nonzero(host.contains_domain)
 requires nonzero(host.origin) requires nonzero(host.same_origin)
 requires nonzero(host.apply) requires nonzero(host.mark_domain);
extern "C" void impl_recursive_call(address state,RecursiveNativeCall call) on cpu;
extern "C" void impl_recursive_domain(address state,usize component,RecursiveDomain domain) on cpu;
extern "C" void impl_recursive_apply(address state,RecursiveValue value) on cpu;
