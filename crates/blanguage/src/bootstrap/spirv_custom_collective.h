module bootstrap.spirv_custom_collective;
import bootstrap.spirv_collective;
import bootstrap.spirv_memory;
import bootstrap.spirv_ops;
import codec.ir_dataflow;

struct CustomTree {
    u32 lane;
    u32 shared;
    u32 pointer;
    u32 remaining;
    u32 value_words;
    u32 tag_words;
    u32 down;
};

struct CustomMerge {
    u32 value_words;
    u32 tag_words;
    u32 label;
};

struct CustomCollectiveHost {
    BlockHost block;
    address definitions;
    usize combine_first;
    usize combine_end;
    CollectiveLayout layout;
    Span identity_code;
    Span project_code;
    Span combine_code;
    Span initial;
    Span source;
    Span projected;
    Span left;
    Span right;
    Span result;
};

struct CustomInput {
    PageInputs source;
    CollectiveLayout layout;
    u32 source_word;
    u32 summary_descriptor;
    u32 active;
    u32 lane;
    u32 shared;
    u32 pointer;
    u32 value_words;
    u32 tag_words;
    u32 head_word;
    u32 tail;
    u32 before;
};

struct CollectiveBranch {
    u64 words;
    u32 next;
    u32 run;
    u32 end;
};

struct CustomSegmentPrefix {
    PageAddress parent;
    u32 bool_type;
    u32 active;
    u32 step;
};

struct CustomSegmentOutput {
    PageAddress source;
    u32 bool_type;
    u32 length;
    u32 from;
    u32 end;
    u32 target;
    u32 target_word;
    u32 count_target;
    u32 count_word;
};

enum SummaryRootMode : u32 { Publish = 0; PublishReset = 1; EmptyCountReset = 2; };

struct CustomSummaryRoot {
    PageAddress target;
    SummaryRootMode mode;
    u32 bool_type;
    u32 zero;
    u32 lane;
    u32 active;
    u32 length;
    u32 width;
    u32 last;
    u32 shared;
    u32 pointer;
    u32 step;
    u32 scope;
    u32 semantics;
};

struct SummaryRootWords {
    u64 words;
    u32 next;
    u32 label;
    u32 group;
};

struct CustomScanWrite {
    PageAddress target;
    u32 active;
    u32 bool_type;
    u32 head;
    u32 step;
    u32 tail;
};

struct CustomPrefix {
    PageAddress target;
    u32 prefix_descriptor;
    u32 head_descriptor;
    u32 head_word;
    u32 width;
    u32 bool_type;
    u32 active;
    u32 step;
    u32 packed;
    u32 words;
    u32 field_count;
};

struct CustomPrefixOpen {
    u64 words;
    u32 next;
    u32 label;
    u32 end;
    u32 head_end;
};

enum CustomCollectivePhase:u32 { Segmented=0; Scan=1; ScanAdd=2; Reduce=3; };

struct CustomCollective {
    CollectiveLayout source_layout;
    u32 value_bytes;
    EntryPass pass;
    CustomCollectivePhase phase;
    u32 tags;
    u32 single_group;
    u32 source_word;
    u32 target_word;
    u32 head_word;
    u32 counter_word;
    usize counter_binding;
    u32 push_pointer;
    u32 push;
};

u32 emit_custom_collective(CustomCollective input, CollectiveSource source_slots,
    NumericDispatch dispatch, PageInputs page, ScalarHost memory, CustomCollectiveHost host) on cpu
    requires nonzero(input.source_layout.component) requires nonzero(host.layout.component)
    requires nonzero(host.block.values.scalar)
    requires nonzero(host.block.ir.inspect) requires nonzero(host.block.textures.declaration)
    requires nonzero(host.block.values.binary);
