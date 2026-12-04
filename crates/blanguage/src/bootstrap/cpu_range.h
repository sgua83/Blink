module bootstrap.cpu_range;
import codec.ir_dataflow;

enum CpuRangePass:u32 { Reduce=0; ReduceTail=1; Scan=2; ScanPrefix=3; ScanAdd=4;
 SegmentReduce=5; SegmentPrefix=6; SegmentFinish=7; };
enum CpuRangeType:u32 { U32=0; Bool=1; Value=2; };
enum CpuRangeOp:u32 { Index=0; Constant=1; Load=2; Store=3; LocalLoad=4; LocalStore=5;
 Add=6; Subtract=7; Equal=8; Or=9; Uniform=10; Break=11; };

struct CpuRangePlan {
 u32 project; u32 identity; u32 apply; u32 finish; u32 packed; u32 prefix; u32 publish;
 u32 payload_bytes; usize summary_words; usize summary_extra; usize buffer_count;
};
// Each borrowed address names one distinct original instruction container.
struct CpuRangeBlocks { address body; address yes; address no; address project; address combine; };
struct CpuRangeInput {
 CpuRangePass pass; u32 has_head; u32 head_word; u32 counted;
 usize source; usize target; usize temporary; usize count_binding; u32 count_word;
 u32 source_word; u32 target_word; usize local_end;
 Span values; Span source_values;
 Span initial; Span left; Span source_registers; Span projected; Span result;
 CpuRangeBlocks blocks;
};
struct CpuRangeBody {
 array<usize,2> ends; usize carry; u32 break_on_head;
};
struct CpuRangeHost {
 Host ir;
 cfn<usize,address,CpuRangeType,usize> reg;
 cfn<void,address,CpuRangeType,usize> local;
 cfn<void,address,address,CpuRangeOp,usize,usize,usize,u32> put;
 cfn<void,address,address> move_block;
 cfn<void,address,usize,address,address> branch;
 cfn<usize,address> ensures memory(read) size;
 cfn<void,address,usize,bool> keep_slot;
};
extern "C" CpuRangePlan cpu_range_plan(CpuRangePass pass,u32 value_bytes,u32 has_head,u32 counted,usize buffers) on cpu;
extern "C" CpuRangeBody cpu_range_body(CpuRangeInput input,CpuRangePlan plan,address context,CpuRangeHost host) on cpu
 requires nonzero(host.ir.inspect)
 requires nonzero(host.reg) requires nonzero(host.local) requires nonzero(host.put)
 requires nonzero(host.move_block) requires nonzero(host.branch) requires nonzero(host.size)
 requires nonzero(host.keep_slot);
