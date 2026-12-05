module bootstrap.ir_reads;
import codec.ir_dataflow;

// The host lends or moves whole instructions. The scheduler owns their order.
// B reports whether the original block was materialized and writes each output phase end.
struct ReadPhases { Span ends; usize instructions; usize registers; };
struct ReadChildren { u32 tag; u32 count; usize test; Span first; Span second; };
struct ReadHost {
 Host ir;
 // The occupied flag precedes an aligned, movable host Inst payload.
 usize slot_offset;
 usize slot_stride;
 cfn<u64,u32> math_outgoing;
 cfn<Node,address,usize> next;
 cfn<usize,address,View> sample;
 cfn<Node,address,address,ReadChildren> children;
 cfn<void,address,address> save;
 cfn<Node,address> ensures memory(read) queued;
 cfn<void,address,address,bool> emit;
 cfn<void,address,address,bool> append;
 cfn<void,address,Span,usize> materialize_prefix;
};
extern "C" bool place_reads(address input,address pending,Span original,Span writes,ReadPhases phases,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.math_outgoing)
 requires nonzero(host.next) requires nonzero(host.sample) requires nonzero(host.children)
 requires nonzero(host.save) requires nonzero(host.queued) requires nonzero(host.emit)
 requires nonzero(host.append) requires nonzero(host.materialize_prefix);
// Only a synchronous child of the current placement may borrow its scratch.
extern "C" bool place_read_block(address input,address pending,Span original,address scratch,Span writes,ReadHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.math_outgoing)
 requires nonzero(host.next) requires nonzero(host.sample) requires nonzero(host.children)
 requires nonzero(host.save) requires nonzero(host.queued) requires nonzero(host.emit) requires nonzero(host.append) requires nonzero(host.materialize_prefix);

extern "C" bool place_read_children(address context, address scratch, ReadChildren children,
    cfn<bool,address,address,u32,Span> place) on cpu requires nonzero(place);
