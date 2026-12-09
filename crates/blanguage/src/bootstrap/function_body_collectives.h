module bootstrap.function_body_collectives;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.operator_types;
import bootstrap.operator_types_builtins;
import bootstrap.function_body_types;

enum ValueKernelError:u32 {Valid=0;Missing=1;Reference=2;};
struct ValueKernelSource {ValueKernelError error;u32 explicit;u64 reference;Text name;Slice captures;Slice types;};
struct ValueKernelFacts {u32 unique;u32 valid;u64 parameters;u64 captures;u32 explicit;u32 uniform;u32 views;u32 reads;u32 writes;};
enum ValueKernelNeed:u32 {Resolve=0;Unknown=1;Signature=2;InvalidSignature=3;Begin=4;Parameter=5;BeginCaptures=6;Capture=7;InvalidCapture=8;PushCapture=9;EndCaptures=10;Explicit=11;Specialize=12;Origin=13;Invoke=14;Ordinary=15;Value=16;Same=17;Publish=18;};
struct ValueKernelStep {ValueCursor cursor;ValueKernelNeed need;u64 index;};
extern "C" ValueKernelSource impl_value_kernel_source(SignatureNode source) on cpu;
extern "C" u32 impl_value_kernel_signature(SignatureNode declaration,u32 invocation,u64 parameters,u64 captures) on cpu;
extern "C" ValueKernelStep impl_advance_value_kernel(inout ValueCursor cursor, inout ValueKernelFacts facts,
    address context, cfn<u32,address,ValueKernelStep,inout<ValueKernelFacts>> apply) on cpu requires nonzero(apply);
struct CollectiveFieldSyntax {u32 member;u32 named;Text name;};
struct CollectiveProjectionHost {cfn<u32,address,u64> root;cfn<u32,address,Text> field;};
enum CollectivePrefixKind:u32 {Plain=0;Arity=1;Prefix=2;WrongName=3;};
struct CollectivePrefixInput {CollectivePrefixKind kind;u64 root;u64 count;Text name;};
extern "C" CollectiveFieldSyntax impl_collective_field_syntax(SignatureNode source) on cpu;
extern "C" u32 impl_collective_project(SignatureNode source,address context,CollectiveProjectionHost host) on cpu requires nonzero(host.root) requires nonzero(host.field);
extern "C" CollectivePrefixInput impl_collective_prefix_input(SignatureNode source) on cpu;
extern "C" u32 impl_collective_read_access(u32 access,u64 components,address context,cfn<u32,address,u64> initialized) on cpu requires nonzero(initialized);
enum ValueKind:u32 {Reduce=0;Scan=1;SegmentedScan=2;SegmentedReduce=3;};
enum NumericNeed:u32 {Source=0;Target=1;Head=2;Count=3;Types=4;Access=5;TargetShape=6;CountShape=7;Capacity=8;Fields=9;CountWrite=10;GrantInput=11;GrantOutput=12;Reads=13;Publish=14;Error=15;};
enum NumericError:u32 {ReduceArity=0;ScanArity=1;SegmentedArity=2;ReduceType=3;ScanType=4;SegmentedType=5;HeadAccess=6;ReduceAccess=7;ScanAccess=8;SegmentedAccess=9;ReduceShape=10;CountShape=11;ScanCapacity=12;SegmentedCapacity=13;};
enum ValueOperation:u32 {Reduce=0;Scan=1;SegmentedReduce=2;};
struct NumericFacts {
 u64 arguments;u64 source;u64 target;u64 count;u64 prefix_count;u64 heads;u64 head_count;
 u32 has_prefix;u32 has_head_prefix;u32 prefix_word;u32 head_count_word;
 u32 source_access;u32 target_access;u32 head_access;u32 count_access;
 u32 numeric;u32 integer;u32 same;u32 source_overlap;u32 head_overlap;
 u32 source_known;u32 source_size;u32 target_known;u32 target_size;u32 count_known;u32 count_size;
};
struct NumericStep {LocalCursor cursor;NumericNeed need;NumericError error;ValueOperation operation;u64 argument;};
struct CollectiveComponent {u32 offset;u32 size;};
struct CollectiveReads {u64 first;u64 second;u64 third;u64 count;};
extern "C" NumericStep impl_advance_numeric(ValueKind kind, CollectiveOperator operation, inout LocalCursor cursor, inout NumericFacts facts,
    address context, cfn<u32,address,NumericStep,inout<NumericFacts>> apply) on cpu requires nonzero(apply);
extern "C" void impl_collective_write_fields(address type,address context,u32 base,u64 count,cfn<CollectiveComponent,address,u64> component,cfn<void,address,u32,u32> write) on cpu requires nonzero(component) requires nonzero(write);
extern "C" void impl_collective_write_count(address context,u32 word,cfn<void,address,u32,u32> write) on cpu requires nonzero(write);
extern "C" CollectiveReads impl_collective_reads(u64 source,u32 second_present,u64 second,u32 third_present,u64 third) on cpu;
enum RecordKind:u32 {Compact=0;Sort=1;};
enum RecordNeed:u32 {Source=0;Predicate=1;Target=2;Count=3;Views=4;FlagInitialized=5;Types=6;CountShape=7;PredicateShape=8;Capacity=9;Key=10;RootRead=11;SourceFacts=12;Elements=13;JoinElements=14;Guarantees=15;Fields=16;CountWrite=17;GrantInput=18;GrantOutput=19;Reads=20;Publish=21;Error=22;KeyComponents=23;SameLength=24;};
enum RecordError:u32 {CompactArity=0;SortArity=1;Descending=2;CompactViews=3;SortViews=4;CompactAccess=5;KeyAccess=6;KeyType=7;SortAccess=8;CompactType=9;SortType=10;CountShape=11;PredicateShape=12;CompactCapacity=13;SortCapacity=14;};
struct RecordCursor {u64 index;u32 phase;};
struct RecordFacts {
 u64 source;u64 predicate;u64 target;u64 count;u64 prefix_count;u64 key_binding;
 u32 has_prefix;u32 source_access;u32 predicate_access;u32 target_access;u32 count_access;
 u32 views;u32 initialized;u32 same_type;u32 count_known;u32 count_size;
 u32 source_known;u32 source_size;u32 predicate_known;u32 predicate_size;u32 target_known;u32 target_size;
 u32 key_access;u32 key_same_prefix;u32 key_numeric;u32 root_read;u32 source_proof;u32 same_length;
};
struct RecordStep {RecordCursor cursor;RecordNeed need;RecordError error;u64 argument;u64 expression;u32 order;u32 set_source;};
struct RecordComponent {u32 scalar;u32 offset;u32 size;};
extern "C" RecordStep impl_advance_record(RecordKind kind, StorageView source, Slice arguments, inout RecordCursor cursor, inout RecordFacts facts,
    address context, cfn<u32,address,RecordStep,inout<RecordFacts>> apply) on cpu requires nonzero(apply);
extern "C" void impl_record_sort_components(address type,address keys,u32 word,u32 order,u64 count,cfn<RecordComponent,address,u64> component,cfn<void,address,u32,u32,u32> push) on cpu requires nonzero(component) requires nonzero(push);
enum CustomNeed:u32 {Source=0;Head=1;Target=2;Types=3;Access=4;Count=5;CountShape=6;TargetShape=7;Capacity=8;Project=9;Identity=10;Combine=11;Fields=12;CountWrite=13;GrantInput=14;GrantOutput=15;Reads=16;Publish=17;Error=18;};
enum CustomError:u32 {Arity=0;Head=1;Type=2;Access=3;CountAccess=4;CountShape=5;Capacity=6;TargetShape=7;};
struct CustomFacts {
 u64 arguments;u64 source;u64 target;u64 heads;u64 count;u64 prefix_count;u64 head_count;
 u32 has_prefix;u32 has_head_prefix;u32 prefix_word;u32 head_count_word;
 u32 source_access;u32 target_access;u32 head_access;u32 count_access;
 u32 same;u32 source_views;u32 target_views;u32 source_overlap;u32 head_overlap;
 u32 source_known;u32 source_size;u32 target_known;u32 target_size;u32 count_known;u32 count_size;
};
struct CustomStep {LocalCursor cursor;CustomNeed need;CustomError error;ValueOperation operation;u64 argument;};
extern "C" CustomStep impl_advance_custom_collection(ValueKind kind, u32 map, inout LocalCursor cursor, inout CustomFacts facts,
    address context, cfn<u32,address,CustomStep,inout<CustomFacts>> apply) on cpu requires nonzero(apply);
struct StageReductionFields { usize source; u32 source_word; usize target; u32 target_word; };
struct StageCountField { usize binding; u32 word; };
struct StageValueStorage {
    address output;
    usize payload_offset;
    address source;
    usize bytes;
    cfn<void,address,address> move_value;
};
struct StageCollectiveEnd {
    StageCountField count;
    address head;
    u32 head_word;
    cfn<void,address,address> move_head;
};
struct StageWrites { array<usize,2> bindings; usize count; };
extern "C" StageWrites impl_write_numeric_stage(ValueOperation operation,u32 operator,StageReductionFields fields,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head);
extern "C" StageWrites impl_write_custom_stage(ValueOperation operation,usize target,StageCollectiveEnd end,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value) requires nonzero(end.move_head);
extern "C" StageWrites impl_write_record_stage(RecordKind operation,usize source,usize target,StageCountField predicate,StageCountField count,StageValueStorage storage) on cpu
 requires nonzero(storage.move_value);
