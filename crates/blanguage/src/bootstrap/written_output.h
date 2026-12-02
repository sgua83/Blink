module bootstrap.written_output;
struct Cursor {u32 phase;u32 flags;u64 index;u64 part;};
enum WrittenNeed:u32 {Binding=0;Resolve=1;Prepare=2;Available=3;Place=4;Initialized=5;Defer=6;BadInit=7;BadAvailable=8;Load=9;ReturnedInitialized=10;Register=11;Plain=12;Complete=13;Next=14;};
struct WrittenFacts {u32 kind;u32 initialized;u32 deferred;u32 available;u32 variants;u64 fields;};
struct WrittenStep {Cursor cursor;WrittenNeed need;};
enum ConditionalNeed:u32 {Binding=0;Place=1;Path=2;Guard=3;Snapshot=4;Prepare=5;Selected=6;Initialized=7;Defer=8;BadInit=9;RestoreInitialization=10;RestorePath=11;Model=12;Resources=13;Register=14;Plain=15;Rebind=16;Complete=17;Next=18;};
struct ConditionalFacts {u32 kind;u32 possible;u32 initialized;u32 deferred;u32 snapshot;u64 guards;u64 fields;};
struct ConditionalStep {Cursor cursor;ConditionalNeed need;};
enum DataNeed:u32 {Path=0;FieldPath=1;Initialized=2;Defer=3;BadInit=4;Elements=5;Resources=6;Restore=7;Complete=8;Next=9;};
struct DataFacts {u32 resources;u32 nonzero;u32 possible;u32 initialized;u32 deferred;u64 fields;u64 guards;};
struct DataStep {Cursor cursor;DataNeed need;};
enum ResourceNeed:u32 {Inspect=0;Guard=1;TruePath=2;ResolveData=3;AvailableData=4;RequireData=5;FalsePath=6;MayOwnData=7;BadData=8;BadDataAbsent=9;AvailableValue=10;MayOwnValue=11;BadValue=12;BadValueAbsent=13;Child=14;Recurse=15;MarkAbsent=16;Complete=17;Next=18;};
struct ResourceFacts {u32 kind;u32 cleanup;u32 possible;u32 available;u32 may_own;u32 present;u32 moved;u64 children;};
struct ResourceStep {Cursor cursor;ResourceNeed need;};
extern "C" Cursor start() on cpu;
extern "C" WrittenStep written_step(Cursor state,WrittenFacts f) on cpu;
extern "C" ConditionalStep conditional_step(Cursor state,ConditionalFacts f) on cpu;
extern "C" DataStep data_step(Cursor state,DataFacts f) on cpu;
extern "C" ResourceStep resource_step(Cursor state,ResourceFacts f) on cpu;

struct OwnershipNode {u32 kind;u32 resource;u32 variant;u64 children;};
struct OwnershipChild {address model;u32 offset;};
struct OwnershipHost {
    cfn<OwnershipNode,address> inspect;
    cfn<void,address,address,u32> restrict_resource;
    cfn<OwnershipChild,address,u64,u32> child;
};
extern "C" void restrict_ownership(address model,u32 offset,address context,OwnershipHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.restrict_resource) requires nonzero(host.child);
