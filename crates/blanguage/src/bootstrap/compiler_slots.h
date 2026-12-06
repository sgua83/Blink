module bootstrap.compiler_slots;

struct CompilerSlot { usize index; u32 status; };
struct CompilerProcessor { u16 group; u8 number; };
struct AssignedProcessor { usize mask; u16 group; };
enum ProcessorSelectionError:u32 { None=0; Empty=1; Duplicate=2; OutsideMask=3; };
struct CompilerSlotSelection { address pool; ProcessorSelectionError error; };
// The compiler owns the pool through the last worker and returns every held slot.
extern "C" address create_compiler_slots(usize workers) on cpu;
extern "C" CompilerSlotSelection create_bound_compiler_slots(usize workers,address processors) on cpu;
extern "C" CompilerSlot take_compiler_slot(address pool,u32 wait) on cpu;
extern "C" void release_compiler_slot(address pool,usize slot) on cpu;
extern "C" void drop_compiler_slots(address pool) on cpu;
extern "C" AssignedProcessor compiler_slot_processor(address pool,usize slot) on cpu;
extern "C" u32 bind_compiler_thread(u16 group,usize mask) on cpu;

// The worker borrows its compiler's pool or inherited semaphore through its last use.
struct CompilerLease { u64 lock; address pool; handle semaphore; usize slot; u32 active; };
extern "C" CompilerLease start_compiler_lease(address pool,handle semaphore,usize slot) on cpu;
extern "C" AssignedProcessor compiler_lease_processor(address lease) on cpu;
extern "C" u32 return_compiler_lease(address lease,cfn<void,handle> release_shared) on cpu
    requires nonzero(release_shared);
extern "C" u32 resume_compiler_lease(address lease,cfn<u32,handle> acquire_shared) on cpu
    requires nonzero(acquire_shared);
