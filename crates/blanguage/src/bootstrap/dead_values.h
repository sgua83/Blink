module bootstrap.dead_values;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.stage_fusion;

enum DceRemovalKind:u32 { Values=0; Division=1; DirectWrite=2; IndexedWrite=3; };
enum DceDivisionChoice:u32 { Quotient=1; Remainder=2; Both=3; };
struct DceResults { u32 present; u32 needed; };
struct DceRemoval { DceRemovalKind kind; u64 value; u64 index; u64 length; u64 word; };
struct CollectiveRows { Span rows; usize register_offset; };
struct DceHost {
    Host ir;
    cfn<InstructionStorage,address> storage;
    cfn<Span,address> read_block;
    cfn<void,address,address> swap_instructions;
    cfn<void,address,u64> discard_prefix;
    cfn<void,address,address,DceRemoval> record;
    cfn<void,address,address,DceDivisionChoice,u64,u64> prune_division;
    cfn<CollectiveRows,address> collective_rows;
    cfn<void,address,u64> resize_collective;
};

// The IR owner enumerates actual results and moves retained instructions.
// B owns every elimination and propagation decision during that borrow.
extern "C" void eliminate_values(address block,Span roots,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.storage) requires nonzero(host.read_block)
   
    requires nonzero(host.swap_instructions) requires nonzero(host.discard_prefix)
    requires nonzero(host.record)
    requires nonzero(host.prune_division) requires nonzero(host.collective_rows) requires nonzero(host.resize_collective);
