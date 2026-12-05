module bootstrap.device_pool;

struct DeviceWorkExtent {
 array<u64,5> tables;
 array<u64,4> capacity;
 u64 plans;
 u64 layers;
 u64 jobs;
 u64 widest;
 u64 outputs;
};

struct DeviceLoad { u64 layers; u64 jobs; };
struct DeviceService {
 f64 layers;
 f64 jobs;
 f64 job_square_per_layer;
 f64 nanoseconds;
 f64 job_nanoseconds_per_layer;
};
struct DeviceReadyGraph {
 address work;
 DeviceWorkExtent extent;
 address codes;
 address roots;
};
struct DevicePending { address rows; u64 head; u64 count; u64 capacity; };
struct DeviceCapacity { u64 bytes; u32 lanes; };

struct DeviceClaim { address jobs; u64 count; };
extern "C" address create_device_pool(address ceilings,u64 count) on cpu;
extern "C" bool await_device_open(address pool,u64 index) on cpu;
extern "C" void enqueue_device_work(address pool,DeviceReadyGraph work,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish);
extern "C" DeviceClaim claim_device_work(address pool,u64 index,u64 bytes,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish);
extern "C" void complete_device_work(address pool,u64 index,DeviceLoad load,f64 elapsed) on cpu;
extern "C" void fail_device_work(address pool,address error,cfn<void,address,u32,address> finish,cfn<void,address> release) on cpu
 requires nonzero(finish) requires nonzero(release);
extern "C" void close_device_pool(address pool,cfn<void,address,u32,address> finish) on cpu requires nonzero(finish);
extern "C" void release_device_claim(DeviceClaim claim) on cpu;
extern "C" void release_device_pool(address pool,cfn<void,address> release) on cpu requires nonzero(release);
