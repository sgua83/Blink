module bootstrap.ownership_release;
import bootstrap.ownership_payload;
import bootstrap.ownership_presence;
import codec.type_layout;
import codec.ir_dataflow;

enum Kind:u32 {Other=0; Owned=1; Data=2;};
enum State:u32 {Inactive=0; Owned=1; Conditional=2;};
enum Entry:u32 {Present=0; ErrorPosition=1;};
enum TreePhase:u32 {Enter=0; Loaded=1; Fields=2; Done=3;};
struct Tree {TreePhase phase; usize index;};
enum TreeAction:u32 {Conditional=0; Data=1; Load=2; Task=3; User=4; Field=5; Variant=6; Complete=7;};
struct TreeNext {TreeAction action; usize field; address condition;};
enum VariantPhase:u32 {Enter=0; Select=1; Yes=2; Emit=3; Done=4;};
enum VariantAction:u32 {Select=0; Drop=1; Rest=2; Complete=3;};
struct BranchCode {
    address builder;
    address output;
    NativeBlocks blocks;
    usize condition;
    address origin;
    cfn<void,address,address> swap;
    cfn<void,address,address,address> emit;
};

extern "C" Entry entry(address owner,u32 pending,u32 stored_words) on cpu;
extern "C" TreeNext resume_tree(inout Tree tree,address value,address owner,address ty,u32 placed,FieldHost fields,address presence) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part);
extern "C" VariantAction resume_variant(inout VariantPhase phase,usize index,usize count,address constant,BranchCode code) on cpu
    requires nonzero(code.swap) requires nonzero(code.emit) requires nonzero(code.blocks.take);
