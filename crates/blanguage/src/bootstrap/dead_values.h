module bootstrap.dead_values;
import codec.ir_dataflow;
import bootstrap.stage_fusion_state;

enum DceRemovalKind:u32 { Values=0; Division=1; DirectWrite=2; IndexedWrite=3; };
struct DceResults { u32 present; u32 needed; };
struct DceRemoval { DceRemovalKind kind; u64 value; u64 index; u64 length; u64 word; };
struct DceHost {
    Host ir;
    usize inst_stride;
    cfn<void,address> drop_inst;
    cfn<void,address,address,DceRemoval> record;
    cfn<void,address,u32,u32> prune_origin;
};

// The IR owner enumerates actual results and moves retained instructions.
// B owns every elimination and propagation decision during that borrow.
extern "C" void eliminate_values(address block,Span roots,address context,DceHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.inst_stride) requires nonzero(host.drop_inst)
    requires nonzero(host.record)
    requires nonzero(host.prune_origin);
