module bootstrap.x64_collective;
import bootstrap.cpu_range;
import bootstrap.scalar_values;
import bootstrap.x64_encoding;
import bootstrap.x64_tail;
import codec.ir_dataflow;
import codec.resource_image;

// The caller lends the body capacity plus 16 bytes for GPR saves and
// 20 bytes for the original Windows x64 unwind stream.
struct LeafOutput { address image; address unwind; };

struct LeafRange { u64 end; u64 unwind_bytes; u32 stack_bytes; };

// A collective may append one 4-byte unit identity and two tail regions.
struct CollectiveLeafOutput { LeafOutput range; address regions; };

struct CompactScatter {
    u32 source; u32 target; u32 flags; u32 prefix;
    u32 stride_offset; u32 flag_word; u32 record_bytes;
};

struct SortKeyEmission {
    u32 buffer_bytes;
    u32 stride_offset;
    u32 word;
    u32 bytes;
    u32 bias;
    u32 floating;
    u32 descending;
    u32 first;
};

struct ReductionRange {
    u64 identity;
    ScalarEncoding scalar;
    u32 source;
    u32 stride_offset;
    u32 source_word;
    ReductionOperator operation;
    u32 count;
    array<u32,4> offsets;
};

struct SegmentedRange {
    ReductionRange values;
    u32 target;
    u32 target_word;
    u32 parameters;
    u32 head_word;
    u32 value_words;
};

struct ScanRange {
    ReductionRange values;
    u32 target;
    u32 target_word;
    u32 parameters;
};

struct SegmentedScanRange {
    ScanRange scan;
    u32 head_word;
    u32 value_words;
};

enum RangeEntry:u32 {
    Map=0; Reduce=1; CustomReduce=2; CustomScan=3; CustomSegmentedReduce=4;
    SegmentedReduce=5; Scan=6; Compact=7; Sort=8; ReduceTail=9; ScanPrefix=10; ScanApply=11;
    SegmentPrefix=12; SegmentApply=13; SegmentedFinish=14; ScanAdd=15; CompactScatter=16;
    SortKey=17; SortHistogram=18; SortScatter=19; SortGather=20;
};

struct RangeSource { Node operation; Span buffers; u32 buffer_bytes; u32 stride_field; Host ir; };

struct RangeLeafStorage {
    address context;
    cfn<CollectiveLeafOutput,address,u64,u64> reserve;
    cfn<void,address,CodeTail> complete;
    TailReferenceHost references;
};

struct CustomSource {
    address values;
    address head;
    usize count_binding;
    u32 count_word;
    u32 counted;
};

struct RangeSink {
    address context;
    RangeLeafStorage leaf;
    CpuCodeParts code;
    cfn<address,address> entry;
    cfn<address,address> initialize;
    cfn<u32,address,address> map;
    cfn<u32,address,CustomSource,CpuRangePass,address> custom;
    CpuStageWrite stage;
};

void emit_builtin_range_entry(RangeSource source, RangeEntry entry, usize key, RangeLeafStorage storage)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(storage.reserve) requires nonzero(storage.complete)
    requires nonzero(storage.references.reserve) requires nonzero(storage.references.publish);

CustomSource resolve_custom_range_source(RangeSource source,CpuRangePass pass) on cpu
    requires nonzero(source.ir.inspect);

void emit_range_entries(RangeSource source, RangeSink sink)
    on cpu requires nonzero(source.ir.inspect) requires nonzero(sink.leaf.reserve) requires nonzero(sink.leaf.complete)
    requires nonzero(sink.leaf.references.reserve) requires nonzero(sink.leaf.references.publish)
    requires nonzero(sink.entry) requires nonzero(sink.initialize) requires nonzero(sink.map)
    requires nonzero(sink.custom) requires nonzero(sink.stage.move_code)
    requires nonzero(sink.stage.move_initializers) requires nonzero(sink.stage.put_continuation);
