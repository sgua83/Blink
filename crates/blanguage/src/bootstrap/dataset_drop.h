module bootstrap.dataset_drop;
import bootstrap.contract_codec;
import codec.ir_dataflow;

enum ParentRelease:u32 {Handle=0; StoredHandle=1; Elements=2; RefreshElements=3;};
enum ElementRelease:u32 {Owned=0; Native=1;};
enum LoopSite:u32 {Cursor=0; Condition=1; Index=2; Advance=3; Loop=4;};
struct DropLoop {usize slot; usize index; usize test; u32 waiting; u32 maximum;};
struct LoopCode {
    address output;
    NativeBlocks blocks;
    array<address,5> origins;
    cfn<usize,address> slot;
    cfn<usize,address,u8> reg;
    cfn<void,address,address,address> emit;
    cfn<void,address,address> swap;
};
extern "C" ParentRelease parent_release(u32 children,u32 nonempty,u32 stored) on cpu;
extern "C" ElementRelease element_release(address model) on cpu;
extern "C" void resume_drop_loop(inout DropLoop loop,address builder,u32 maximum,usize length,LoopCode code) on cpu
    requires nonzero(code.slot) requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(code.swap)
    requires nonzero(code.blocks.take);
