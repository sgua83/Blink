module bootstrap.written_output;
struct OutputCursor {u32 phase;u64 index;};
enum WrittenOp:u32 {Binding=0;Resolve=1;Prepare=2;Available=3;Place=4;Initialized=5;Defer=6;Register=7;Plain=8;};
enum WrittenNeed:u32 {BadInit=0;BadAvailable=1;Load=2;ReturnedInitialized=3;Complete=4;};
struct WrittenFacts {u32 kind;u32 initialized;u32 deferred;u32 available;u32 variants;u64 fields;};
extern "C" WrittenNeed written_advance(inout OutputCursor cursor,inout WrittenFacts facts,address context,cfn<u32,address,WrittenOp,u64,inout<WrittenFacts>> apply) on cpu
    requires nonzero(apply);
enum ConditionalOp:u32 {Binding=0;Place=1;Path=2;Guard=3;Snapshot=4;Prepare=5;Selected=6;Initialized=7;Defer=8;RestoreInitialization=9;RestorePath=10;Model=11;Register=12;Plain=13;Rebind=14;};
enum ConditionalNeed:u32 {BadInit=0;Resources=1;Complete=2;};
struct ConditionalFacts {u32 kind;u32 possible;u32 initialized;u32 deferred;u64 guards;u64 fields;};
extern "C" ConditionalNeed conditional_advance(inout OutputCursor cursor,inout ConditionalFacts facts,address context,cfn<u32,address,ConditionalOp,u64,inout<ConditionalFacts>> apply) on cpu
    requires nonzero(apply);
enum DataOp:u32 {Path=0;FieldPath=1;Initialized=2;Defer=3;Restore=4;};
enum DataNeed:u32 {BadInit=0;Elements=1;Resources=2;Complete=3;};
struct DataFacts {u32 resources;u32 nonzero;u32 possible;u32 initialized;u32 deferred;u64 fields;u64 guards;};
extern "C" DataNeed data_advance(inout OutputCursor cursor,inout DataFacts facts,address context,cfn<u32,address,DataOp,u64,inout<DataFacts>> apply) on cpu
    requires nonzero(apply);
enum ResourceOp:u32 {Inspect=0;Guard=1;TruePath=2;ResolveData=3;AvailableData=4;FalsePath=5;MayOwnData=6;AvailableValue=7;MayOwnValue=8;Child=9;MarkAbsent=10;};
enum ResourceNeed:u32 {RequireData=0;BadData=1;BadDataAbsent=2;BadValue=3;BadValueAbsent=4;Recurse=5;Complete=6;};
struct ResourceFacts {u32 kind;u32 cleanup;u32 possible;u32 available;u32 may_own;u32 present;u32 moved;u64 children;};
extern "C" ResourceNeed resource_advance(inout OutputCursor cursor,inout ResourceFacts facts,address context,cfn<u32,address,ResourceOp,u64,inout<ResourceFacts>> apply) on cpu
    requires nonzero(apply);

struct OwnershipNode {u32 kind;u32 resource;u32 variant;u64 children;};
struct OwnershipChild {address model;u32 offset;};
struct OwnershipHost {
    cfn<OwnershipNode,address> inspect;
    cfn<void,address,address,u32> restrict_resource;
    cfn<OwnershipChild,address,u64,u32> child;
};
extern "C" void restrict_ownership(address model,u32 offset,address context,OwnershipHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.restrict_resource) requires nonzero(host.child);

