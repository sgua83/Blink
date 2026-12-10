module bootstrap.ir_pipeline;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.ir_rewrite;
import bootstrap.stage_fusion;
import bootstrap.stage_fusion_state;

// Complete Select control borrows one original Stage. Scratch is overwritten
// before every plan; output rows live only until that branch is emitted.
// B holds the selection traversal. Rust moves the original typed instructions.
struct SelectionSlot { usize yes; usize no; };
struct SelectionValue { usize slot; usize destination; usize yes; usize no; };
struct SelectionInput { Span registers; usize local_count; usize domain; };
struct StageCode { address code; SelectionInput input; Span tiles; };
struct SelectionTail { Span code; usize capacity; };
struct SelectionPlan { address values; usize count; };
struct SelectionHost {
 cfn<Span,address> ensures memory(read) block;
 cfn<InstructionStorage,address> storage;
 cfn<SelectionTail,address,usize> start;
 cfn<void,address,address> keep;
 cfn<void,address,usize,SelectionValue> emit;
 cfn<void,address,usize> discard;
 cfn<void,address,usize> set_len;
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
 cfn<PipelineAccess,address> ensures memory(read) access;
 cfn<void,address,usize> truncate;
 RewriteHost rewrite;
 cfn<FusionLayout,address,address> layout;
 cfn<void,address,usize,usize,usize> commit;
};
struct PipelineProgram {
 PipelineFusion fusion;
 usize boundary_offset;
 cfn<u32,address,u32,Span> batch;
 cfn<void,address,usize> removed;
 cfn<void,address> origin;
};
struct PipelineValues { address project; address identity; address combine; };
struct PipelineStageHost {
 Host ir; address context;
 cfn<PipelineValues,address> custom;
 cfn<void,address> optimize_value;
 cfn<void,address> flow;
 cfn<void,address> eliminate;
 cfn<void,address,usize> resize_root;
 cfn<void,address,usize> trim_publication;
 RewriteHost rewrite;
 cfn<StageCode,address> ensures memory(read) select_source;
 SelectionHost selection;
 cfn<PipelineAccess,address> ensures memory(read) access;
 cfn<void,address,Span,Span,Span> commit_bindings;
 cfn<void,address> compact;
};
extern "C" void optimize_program(Span stages,PipelineProgram host) on cpu
 requires nonzero(host.fusion.ir.inspect)
 requires nonzero(host.fusion.access) requires nonzero(host.fusion.truncate)
 requires nonzero(host.fusion.rewrite.inspect) requires nonzero(host.fusion.layout)
 requires nonzero(host.fusion.commit) requires nonzero(host.batch) requires nonzero(host.removed)
 requires nonzero(host.origin);
extern "C" void optimize_stage(PipelineStageHost host,u32 has_tiles) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.custom)
 requires nonzero(host.optimize_value)
 requires nonzero(host.flow) requires nonzero(host.eliminate)
 requires nonzero(host.resize_root) requires nonzero(host.trim_publication)
 requires nonzero(host.rewrite.inspect) requires nonzero(host.access) requires nonzero(host.commit_bindings)
 requires nonzero(host.select_source)
 requires nonzero(host.selection.block) requires nonzero(host.selection.storage)
 requires nonzero(host.selection.start) requires nonzero(host.selection.keep) requires nonzero(host.selection.emit)
 requires nonzero(host.selection.discard) requires nonzero(host.selection.set_len) requires nonzero(host.selection.release)
 requires nonzero(host.compact);
