module bootstrap.dataset_drop;
import bootstrap.contract_codec;
import codec.ir_dataflow;

enum ParentRelease:u32 {Handle=0; StoredHandle=1; Elements=2; RefreshElements=3;};
enum ElementRelease:u32 {Owned=0; Native=1;};
enum LoopSite:u32 {Cursor=0; Condition=1; Index=2; Advance=3; Loop=4;};
struct DropLoop {usize slot; usize index; usize test; u32 index_maximum;};
struct LoopCode {
    address output;
    NativeBlocks blocks;
    cfn<usize,address> slot;
    cfn<usize,address,u8> reg;
    cfn<void,address,address,LoopSite> emit;
    cfn<void,address,address> swap;
};
extern "C" ParentRelease parent_release(u32 children,u32 nonempty,u32 stored) on cpu;
extern "C" ElementRelease element_release(address model) on cpu;
extern "C" DropLoop begin_drop_loop(address context,u32 maximum,usize length,LoopCode code) on cpu
    requires nonzero(code.slot) requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(code.swap);
extern "C" void finish_drop_loop(address context,DropLoop loop,LoopCode code) on cpu
    requires nonzero(code.emit) requires nonzero(code.swap) requires nonzero(code.blocks.take);

enum CleanupInput:u32 {Dataset=0; Owned=1; Value=2;};
extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,usize count,
    cfn<void,address,usize> emit_register) on cpu requires nonzero(emit_register);
