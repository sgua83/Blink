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
extern "C" Cursor impl_start() on cpu;
extern "C" BeginStep impl_begin_step(Cursor state,BeginFacts facts) on cpu;
extern "C" SequenceStep impl_sequence_step(Cursor state,u64 count,u32 possible,u32 continuing) on cpu;
extern "C" FinishStep impl_finish_step(Cursor state,FinishFacts facts) on cpu;
extern "C" u32 impl_written_consumer(u32 kind) on cpu;
extern "C" u64 impl_parameter(u64 count,address context,cfn<u32,address,u64> equal) on cpu requires nonzero(equal);
struct BranchCursor { u32 phase; };
struct BranchFacts { u32 truth; u32 outer_control; u32 condition_uniform; u32 yes_live; u32 no_live; };
enum BranchNeed:u32 { KnownYes=0; KnownNo=1; DynamicYes=2; DynamicNo=3; OnlyYes=4; OnlyNo=5; Both=6; Neither=7; Complete=8; };
struct BranchStep { BranchCursor cursor; BranchNeed need; u32 uniform; };
extern "C" BranchStep impl_branch_step(BranchCursor cursor,BranchFacts facts) on cpu;
struct SelectionMergeInput {u32 truth;u32 yes_live;u32 no_live;u32 returns;u32 uniform;};
enum SelectionInitChoice:u32 {None=0;Yes=1;No=2;};
enum SelectionEffectsChoice:u32 {Yes=0;No=1;Merge=2;};
enum SelectionPathChoice:u32 {Yes=0;No=1;Either=2;Impossible=3;};
enum SelectionFlowChoice:u32 {Yes=0;No=1;Union=2;};
enum SelectionEnvChoice:u32 {Yes=0;No=1;Join=2;};
struct SelectionMergePlan {
 SelectionInitChoice remember_init; u32 keep_yes_regions; u32 keep_no_regions;
 SelectionEffectsChoice effects; SelectionPathChoice path; u32 select_exits;
 SelectionFlowChoice flow; SelectionEnvChoice env; u32 restore_init; u32 control_uniform;
};
extern "C" SelectionMergePlan impl_selection_merge(SelectionMergeInput input) on cpu;
struct SelectionCursor {u32 phase;};
struct SelectionFacts {u32 continuing;u32 present;u32 other;u32 outer;u32 condition;};
enum SelectionNeed:u32 {Prepare=0;Modified=1;EnterYes=2;Yes=3;Missing=4;EnterNo=5;No=6;Same=7;Finish=8;};
struct SelectionStep {SelectionCursor cursor;SelectionNeed need;u32 uniform;};
extern "C" SelectionStep impl_selection_step(SelectionCursor cursor,SelectionFacts facts) on cpu;
struct OwnerName {address data;u64 length;};
struct OwnerBinding {u32 original;u32 may_own;u32 reference;};
enum OwnerSource:u32 {End=0;Different=1;Overlap=2;};
extern "C" u32 impl_is_owner_candidate(OwnerName name, OwnerBinding binding) on cpu;
extern "C" u32 impl_retain_owner(address context,
 cfn<u32,address> append_resource, cfn<u32,address> restrict, cfn<OwnerSource,address> next_source) on cpu
 requires nonzero(append_resource) requires nonzero(restrict) requires nonzero(next_source);
extern "C" void impl_sort_owner_names(address names, u64 count) on cpu;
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
struct StageAppends { address records; u64 root; u64 count; u64 capacity; };
struct StageAppendRow { usize output; usize counter; u32 word; };
struct StageReadRow { usize binding; u32 start; u32 end; u32 cross; };
struct StageWriteRow { usize binding; u32 start; u32 end; };
enum StageParallelAccessIssue:u32 { Clear=0; AppendRead=1; CrossWrite=2; };
struct StageParallelAccessResult { StageParallelAccessIssue issue; usize binding; };
extern "C" void impl_stage_appends_insert(inout StageAppends store, usize output, usize counter, u32 word) on cpu;
extern "C" void impl_stage_appends_drop(inout StageAppends store) on cpu;
extern "C" u32 impl_stage_appends_contains(read StageAppends store, usize binding) on cpu;
extern "C" u32 impl_stage_appends_admission(u32 views, u32 overlaps, usize target, usize counter, u32 word, read StageAppends store) on cpu;
extern "C" void impl_stage_appends_copy(read StageAppends store, address out) on cpu;
struct StageWriteProofRow { u32 start; u32 end; address proof; };
struct StageRange { u32 offset; u32 bytes; };
enum StageOutputMode:u32 { None=0; Atomic=1; Element=2; };
enum StageAtomicAction:u32 { Begin=0; Join=1; Forget=2; Assign=3; };
struct StageElementCandidate { usize binding; usize index; u32 present; u32 same_type; };
extern "C" StageParallelAccessResult impl_stage_parallel_access(read StageAppends store,
    address reads, usize read_count, address writes, usize write_count) on cpu;
extern "C" StageOutputMode impl_stage_output_mode(u32 access, u32 prefix, u32 selection, read StageAppends appends, usize binding) on cpu;
extern "C" void impl_stage_atomic_output(address writes, usize write_count, address ranges, usize range_count,
    address context, cfn<void,address,StageAtomicAction,u64,inout<address>> apply) on cpu requires nonzero(apply);
extern "C" usize impl_stage_element_output(address items, usize count, usize binding, usize expected_index) on cpu;
