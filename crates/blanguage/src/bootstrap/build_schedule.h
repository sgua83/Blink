module bootstrap.build_schedule;

struct ScheduleCounts { u64 ready; u64 unfinished; };
struct UnitRange { u64 start; u64 count; };
struct WorkQueue {
 address ready;
 address waiting;
 address following;
 address followers;
 address counts;
};
struct WorkState {
 WorkQueue queue;
 u64 lock;
 u64 changed;
 u64 failure;
 address outputs;
 u64 stride;
 address error;
};
struct WorkHost {
 cfn<u32,address,u64,address,address,address> execute;
 cfn<void,address,address> move_error;
 cfn<void,address> drop_error;
 cfn<void,address,u32> system_error;
};

extern "C" void run_worker(address owner,address context,address error,WorkHost host) on cpu
 requires nonzero(host.execute) requires nonzero(host.move_error)
 requires nonzero(host.drop_error) requires nonzero(host.system_error);
extern "C" void fail_worker_start(address owner,address error,WorkHost host) on cpu
 requires nonzero(host.move_error) requires nonzero(host.drop_error);
extern "C" u32 finish_work(address owner,u64 units,cfn<void,address> drop_output) on cpu
 requires nonzero(drop_output);

// Existing CPU and GPU workers claim ordinals in the original stage order.
struct ResourceProgram { u64 stages; u32 cpu; };
struct PreparedGpu { address end; u32 ready; };
struct ResourceJob { u64 row; u64 stage; };
extern "C" ResourceJob resource_job(address rows,u64 count,u64 stride,u64 ordinal) on cpu;
struct ResourceHost {
 cfn<ResourceProgram,address,u64> ensures memory(read) describe;
 cfn<void,address,u64,u64> cpu_range;
 cfn<u32,address,u64> compile_cpu;
 cfn<PreparedGpu,address,u64> prepare_gpu;
 cfn<u32,address,u64> compile_gpu;
 cfn<void,address,u64,u64> emit_cpu;
 cfn<void,address,u64,u64> emit_gpu;
};
extern "C" void compile_resource_images(u64 count,address context,ResourceHost host) on cpu
 requires nonzero(host.describe) requires nonzero(host.cpu_range) requires nonzero(host.compile_cpu)
 requires nonzero(host.prepare_gpu) requires nonzero(host.compile_gpu)
 requires nonzero(host.emit_cpu) requires nonzero(host.emit_gpu);
