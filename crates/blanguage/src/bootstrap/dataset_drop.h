module bootstrap.dataset_drop;
import bootstrap.contract_codec;

enum ParentRelease:u32 {Handle=0; StoredHandle=1; Elements=2; RefreshElements=3;};
enum ElementRelease:u32 {Owned=0; Native=1;};
enum LoopSite:u32 {Condition=0; Index=1;};
enum LoopBinary:u32 {Positive=0; Previous=1;};
struct DropLoop {usize slot; usize index; usize test; u32 index_maximum;};
struct LoopHost {
    cfn<usize,address> start;
    cfn<usize,address,usize> load;
    cfn<usize,address,u32,LoopSite> constant;
    cfn<usize,address,LoopBinary,usize,usize> binary;
    cfn<void,address> body;
    cfn<void,address,usize,usize> advance;
    cfn<void,address,usize> finish;
};
extern "C" ParentRelease parent_release(u32 children,u32 nonempty,u32 stored) on cpu;
extern "C" ElementRelease element_release(address model) on cpu;
extern "C" DropLoop begin_drop_loop(address context,u32 maximum,LoopHost host) on cpu
    requires nonzero(host.start) requires nonzero(host.load) requires nonzero(host.constant)
    requires nonzero(host.binary) requires nonzero(host.body);
extern "C" void finish_drop_loop(address context,DropLoop loop,LoopHost host) on cpu
    requires nonzero(host.advance) requires nonzero(host.finish);

enum CleanupInput:u32 {Dataset=0; Owned=1; Value=2;};
extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,usize count,
    cfn<void,address,usize> emit_register) on cpu requires nonzero(emit_register);
