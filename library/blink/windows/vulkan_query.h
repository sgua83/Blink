module blink.windows.vulkan_query;

struct TimestampQueries {
    u64 pool;
    u32 count;
};

extern "C" i32 begin_timestamp_queries(address owner, address device, address commands, u32 count,
    cfn<i32,address,address,address,address> create, cfn<void,address,u64,u32,u32> reset)
    on cpu requires nonzero(create) requires nonzero(reset);
extern "C" void write_timestamp(address owner, address commands, u32 index,
    cfn<void,address,u32,u64,u32> record) on cpu requires nonzero(record);
extern "C" i32 read_timestamps(address owner, address device, address output,
    cfn<i32,address,u64,u32,u32,usize,address,u64,u32> results) on cpu requires nonzero(results);
extern "C" void release_timestamp_queries(address owner, address device,
    cfn<void,address,u64,address> destroy) on cpu requires nonzero(destroy);
extern "C" f64 timestamp_milliseconds(address stamps, u32 count, u32 bits, f32 period_ns, address stages) on cpu;
