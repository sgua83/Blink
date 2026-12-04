module bootstrap.ir_pipeline;
import codec.ir_dataflow;
import bootstrap.ir_rewrite;

// Complete Select control borrows one original Stage. Scratch is overwritten
// before every plan; output rows live only until that branch is emitted.
// B holds the selection traversal. Rust moves the original typed instructions.
struct SelectionSlot { usize yes; usize no; };
struct SelectionValue { usize slot; usize destination; usize yes; usize no; };
struct SelectionInput { Span registers; usize local_count; usize domain; };
struct SelectionChildren { address first; address second; };
struct SelectionStage { address code; SelectionInput input; };
struct SelectionTail { Span code; usize capacity; };
struct SelectionPlan { address values; usize count; };
struct SelectionEdit { SelectionChildren arms; usize condition; SelectionPlan plan; address keep; };
struct SelectionHost {
 Host ir;
 cfn<Span,address> ensures memory(read) block;
 cfn<SelectionChildren,address> children;
 cfn<SelectionTail,address,usize> start;
 cfn<void,address,address> keep;
 cfn<void,address,address,SelectionEdit> apply;
 cfn<void,SelectionTail> release;
};

// Complete optimization control borrows the original Program and Stage owners.
// Views expire before callbacks mutate those owners. Work stays in the original
// synchronous native Worker batch; its actual io::Error remains with the host.
struct PipelineField { usize binding; u32 word; u32 present; };
struct PipelineAccess {
 Span reads; Span writes; Span cross;
 usize domain; PipelineField prefix; PipelineField selection;
 u32 boundary;
};
struct FusionLayout { RewriteSpan code; RewriteOffsets offsets; };
struct PipelineFusion {
 Host ir; address context;
 cfn<address,address,usize> at;
 cfn<PipelineAccess,address> ensures memory(read) access;
 cfn<void,address,usize,usize> swap;
 cfn<void,address,usize> truncate;
 RewriteHost rewrite;
 cfn<FusionLayout,address,address> layout;
 cfn<void,address,address> origin;
 cfn<void,address,address> retain;
 cfn<void,address,usize,usize,usize> commit;
 cfn<void,address,usize> joined;
};
struct PipelineProgram {
 PipelineFusion fusion;
 cfn<u32,address,u32> batch;
 cfn<void,address,usize> removed;
 cfn<void,address,usize> boundary;
 cfn<void,address> origin;
};
struct PipelineValues { address project; address identity; address combine; };
struct PipelineValue {
 cfn<void,address> flow;
 cfn<void,address> eliminate;
 cfn<void,address> compact;
};
struct PipelineStageHost {
 Host ir; address context; PipelineValue values;
 cfn<address,address> ensures memory(read) stage;
 cfn<PipelineValues,address> custom;
 cfn<void,address> flow;
 cfn<void,address> eliminate;
 cfn<u32,address> words;
 cfn<u32,address,u32> prune;
 cfn<SelectionStage,address> ensures memory(read) select_source;
 SelectionHost selection;
 cfn<void,address> bindings;
 cfn<void,address> release_words;
 cfn<void,address> compact;
};
struct PipelineRead {
 Span words;
 address registers;
 cfn<u32,address,usize> ensures memory(read) scalar_bytes;
};
enum PipelineRootAction:u32 { Keep=0; Drop=1; Trim=2; };
struct PipelineRootEdit { PipelineRootAction action; usize count; };
struct PipelineMap {
 Span code; Span tiles; PipelineField prefix; PipelineField selection;
 address flags; usize flag_words;
 address output; cfn<void,address,usize,bool> append;
 address cross; usize cross_count;
};
extern "C" void optimize_program(usize count,PipelineProgram host) on cpu
 requires nonzero(host.fusion.ir.inspect) requires nonzero(host.fusion.at)
 requires nonzero(host.fusion.access) requires nonzero(host.fusion.swap) requires nonzero(host.fusion.truncate)
 requires nonzero(host.fusion.rewrite.inspect) requires nonzero(host.fusion.layout)
 requires nonzero(host.fusion.origin) requires nonzero(host.fusion.retain) requires nonzero(host.fusion.commit)
 requires nonzero(host.fusion.joined) requires nonzero(host.batch) requires nonzero(host.removed)
 requires nonzero(host.boundary) requires nonzero(host.origin);
extern "C" void optimize_stage(PipelineStageHost host,u32 has_tiles) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.stage) requires nonzero(host.custom)
 requires nonzero(host.values.flow) requires nonzero(host.values.eliminate) requires nonzero(host.values.compact)
 requires nonzero(host.flow) requires nonzero(host.eliminate) requires nonzero(host.words)
 requires nonzero(host.prune) requires nonzero(host.bindings) requires nonzero(host.select_source)
 requires nonzero(host.selection.ir.inspect) requires nonzero(host.selection.block) requires nonzero(host.selection.children)
 requires nonzero(host.selection.start) requires nonzero(host.selection.keep) requires nonzero(host.selection.apply) requires nonzero(host.selection.release)
 requires nonzero(host.release_words) requires nonzero(host.compact);
extern "C" void optimize_value(address value,PipelineValue host) on cpu
 requires nonzero(host.flow) requires nonzero(host.eliminate) requires nonzero(host.compact);
extern "C" usize optimize_bindings(PipelineMap input,Host ir,Span words) on cpu
 requires nonzero(ir.inspect) requires nonzero(input.append);


extern "C" PipelineRootEdit optimize_root(address instruction,u32 preserve_scope,PipelineRead host,RewriteHost rewrite) on cpu
 requires nonzero(host.scalar_bytes) requires nonzero(rewrite.inspect);
