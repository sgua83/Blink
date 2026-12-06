module bootstrap.ownership_cleanup;
enum Kind:u32 {Unknown=0;Value=2;Owned=3;Data=4;};
struct Info {u32 flags;u64 count;};
struct Field {u32 word;address ty;};
struct Host {
 cfn<Info,address> inspect;
 cfn<void,address,u32,address,address,Info> selected;
 cfn<void,address,u32,address,address> fields;
 cfn<address,address,u64> child;
 cfn<u32,address,u64,u32> offset;
 cfn<u32,address,u64> word;
 cfn<Field,address,u64> field;
 cfn<void,address,u64,address,address> emit;
};

struct CleanupNode { address node; Kind kind; };
struct CleanupHost {
    usize borrow_size;
    usize borrow_align;
    cfn<Info,address> owner;
    cfn<u32,address> data;
    cfn<void,address,address,Info> owner_views;
    cfn<CleanupNode,address,usize> child;
    cfn<CleanupNode,address> element;
    cfn<void,address> initialize;
    cfn<void,address> drop_borrow;
    cfn<void,address,address> restrict_owner;
    cfn<void,address,address> restrict_data;
    cfn<void,address> unresolved;
    cfn<void,address,address> merge;
};
extern "C" address cleanup_begin(CleanupNode subject,address output,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data) requires nonzero(host.owner_views)
    requires nonzero(host.initialize);
extern "C" address cleanup_advance(address top,bool stored,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data) requires nonzero(host.owner_views)
    requires nonzero(host.child) requires nonzero(host.element) requires nonzero(host.initialize)
    requires nonzero(host.drop_borrow) requires nonzero(host.restrict_owner) requires nonzero(host.restrict_data)
    requires nonzero(host.unresolved) requires nonzero(host.merge);
extern "C" void cleanup_cancel(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow);

extern "C" void views(address node,u32 offset,address path,address context,Info info,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset);
extern "C" void views_active(address node,u32 offset,address path,address context,Info info,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset);
extern "C" void views_selected(address node,u32 offset,address path,address context,Info info,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset);
extern "C" void fields(address list,u64 count,u32 offset,address path,address context,Host host) on cpu
 requires nonzero(host.word) requires nonzero(host.field) requires nonzero(host.emit);

enum UserInput:u32 { Ready=0; Arity=1; Target=2; };
enum UserPayload:u32 { Scalar=0; Resource=1; Extract=2; NeedOwner=3; NeedWrapper=4; };
extern "C" UserInput user_input(bool wrapping,u64 count,bool cpu_application) on cpu;
extern "C" UserPayload user_payload(bool wrapping,bool owner,bool wrapper,bool resource) on cpu;
