module bootstrap.ownership_cleanup;
import bootstrap.ownership_payload;
import bootstrap.ownership_presence;
import codec.type_layout;

struct CleanupHost {
    PayloadOffsets offsets;
    usize borrow_size;
    usize borrow_align;
    cfn<u64,address> count;
    cfn<u32,address> data_maximum;
    cfn<void,address,address> owner_views;
    cfn<address,address,u64> child;
    cfn<void,address> initialize;
    cfn<void,address> drop_borrow;
    cfn<void,address,address> restrict;
    cfn<void,address> unresolved;
    cfn<void,address,address> merge;
};
extern "C" address cleanup_begin(Item subject,address output,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum)
    requires nonzero(host.owner_views) requires nonzero(host.initialize);
extern "C" address cleanup_advance(address top,bool stored,CleanupHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.data_maximum) requires nonzero(host.owner_views)
    requires nonzero(host.child) requires nonzero(host.initialize)
    requires nonzero(host.drop_borrow) requires nonzero(host.restrict)
    requires nonzero(host.unresolved) requires nonzero(host.merge);
extern "C" void cleanup_cancel(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow);

extern "C" void views(address node,u32 offset,address path,address root_ty,address context,
    u32 mode,PayloadOffsets offsets,cfn<u64,address> count,cfn<address,address,u64> child,
    cfn<void,address,u64,address,address> emit,FieldHost fields,bootstrap.ownership_presence::Host presence) on cpu
    requires nonzero(count) requires nonzero(child) requires nonzero(emit)
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child)
    requires nonzero(fields.part)
    requires nonzero(presence.drop_payload)
    requires nonzero(presence.condition_substitute)
    requires nonzero(presence.input_offset);

enum UserInput:u32 { Ready=0; Arity=1; Target=2; };
enum UserPayload:u32 { Scalar=0; Resource=1; Extract=2; NeedOwner=3; NeedWrapper=4; };
extern "C" UserInput user_input(bool wrapping,u64 count,bool cpu_application) on cpu;
extern "C" UserPayload user_payload(bool wrapping,bool owner,bool wrapper,bool resource) on cpu;
