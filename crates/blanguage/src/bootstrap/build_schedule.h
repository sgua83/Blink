module bootstrap.build_schedule;

enum BuildWork : u64 {
    SourceDeclarations=0u64;
    ModuleContract=1u64;
    ModuleObject=2u64;
    EntryCode=3u64;
    EntryLink=4u64;
    Object=5u64;
    Archive=6u64;
    SourceCheck=7u64;
    ModuleBinding=8u64;
    ModuleInstance=9u64;
    ModuleContractRecord=10u64;
    ModuleCode=11u64;
    ModuleView=12u64;
    ModuleViewFunction=13u64;
};

struct BuildNode { u64 source; BuildWork work; u64 detail; u64 binding; };
struct WorkState {
 address queue;
 u64 initial_jobs;
 u64 lock;
 u64 changed;
 u64 failure;
 u64 failure_order;
 address outputs;
 u64 stride;
 address error;
 handle done;
 address contracts;
 u64 in_flight;
};
enum WorkCompletion : u64 { Failed=0u64; Complete=1u64; BindModule=2u64; PublishDeclarations=3u64; PublishInstanceInputs=4u64; PrepareEmission=5u64; PrepareViews=6u64; Resume=7u64; PrepareViewFunctions=8u64; };
struct WorkDependency { u64 producer; u64 consumer; };
struct WorkResult { WorkCompletion completion; u64 checks; u64 children; address dependencies; u64 dependency_count; };
struct WorkHost {
 cfn<void,address,address,u64,BuildNode,address,address,address,handle> execute;
 cfn<void,address,address> move_error;
 cfn<void,address> drop_error;
 cfn<void,address,u32> system_error;
};

extern "C" address create_build_queue(u64 jobs,u32 device) on cpu;
extern "C" void release_build_queue(address queue) on cpu;
extern "C" void set_build_node(address queue,u64 index,BuildNode node) on cpu;
extern "C" bool reserve_build_edges(address queue,u64 required) on cpu;
extern "C" void link_build_nodes(address queue,u64 producer,u64 consumer) on cpu;
extern "C" void activate_build_queue(address queue) on cpu;

extern "C" void run_worker(address owner,address context,address error,handle semaphore,WorkHost host) on cpu
 requires nonzero(host.execute) requires nonzero(host.move_error)
 requires nonzero(host.drop_error) requires nonzero(host.system_error);
extern "C" void publish_work(address owner,u64 index,WorkResult result,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error) requires nonzero(host.system_error);
extern "C" void fail_worker_start(address owner,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error);
extern "C" u32 finish_work(address owner,u64 units,u64 jobs,cfn<void,address> drop_output) on cpu
 requires nonzero(drop_output);

// The worker batch borrows the ranges until all claimed work finishes.
enum ResourceWork : u32 { Cpu=0; Gpu=1; GpuPageError=2; Root=3; Function=4; };
struct EmissionInputs { u64 programs; u64 functions; u32 root; };
struct ResourceProgram { u64 stages; ResourceWork work; };
struct PreparedGpu { u64 slot; ResourceWork work; };
struct ResourceRange { u64 slot; u64 stages; ResourceWork work; };
struct ResourceBatch { address ranges; u64 count; u64 jobs; u64 cpu_stages; u64 gpu_stages; };
struct ResourceHost {
 cfn<ResourceProgram,address,u64> ensures memory(read) describe;
 cfn<PreparedGpu,address,u64> prepare_gpu;
 cfn<u32,address,ResourceBatch> compile;
 cfn<void,address,u64,u64> emit_cpu;
 cfn<void,address,u64,u64> emit_gpu;
};
extern "C" void compile_native_emission(EmissionInputs inputs,address context,ResourceHost host) on cpu
 requires nonzero(host.describe) requires nonzero(host.prepare_gpu) requires nonzero(host.compile)
 requires nonzero(host.emit_cpu) requires nonzero(host.emit_gpu);

struct BatchOrder { u64 claimed; u64 limit; u64 failure; u64 done; };
struct BatchClaim { u64 ordinal; u32 last; };
struct BatchFailure { u32 stop; u32 retain; };

// Each slot has one worker. The receipt bytes are consumed only after join.
struct BatchValues { address output; address initialized; u64 stride; };
extern "C" BatchClaim claim_batch(address order) on cpu;
extern "C" u32 stop_batch(address order) on cpu;
extern "C" BatchFailure fail_batch(address order,u64 ordinal) on cpu;
extern "C" address batch_output_slot(BatchValues values,u64 ordinal) on cpu;
extern "C" void release_batch_outputs(BatchValues values,u64 count,cfn<void,address> destroy) on cpu
 requires nonzero(destroy);

struct JobserverEvent { handle event; u32 status; };
struct JobserverWait { u32 acquired; u32 status; };

extern "C" handle open_inherited_jobserver() on cpu;
extern "C" void close_jobserver_handle(handle object) on cpu;
extern "C" JobserverEvent create_jobserver_event() on cpu;
extern "C" void finish_jobserver_batch(handle event) on cpu;
extern "C" JobserverWait wait_jobserver_batch(handle event,handle semaphore) on cpu;
extern "C" u32 acquire_jobserver_permit(handle semaphore) on cpu;
extern "C" void release_jobserver_permit(handle semaphore) on cpu;


struct BatchScope { u64 local; handle done; handle semaphore; };
struct BatchBounds { u64 claimed; u64 limit; };
struct BatchLaunchHost {
 cfn<BatchBounds,address> bounds;
 cfn<u32,address,handle> spawn;
};
extern "C" u32 launch_batch(BatchScope scope,address context,BatchLaunchHost host) on cpu
 requires nonzero(host.bounds) requires nonzero(host.spawn);
