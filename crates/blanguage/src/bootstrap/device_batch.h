module bootstrap.device_batch;

struct DeviceWords { address data; u64 words; };
struct DeviceBatchRequest {
 array<DeviceWords,5> input;
 array<u32,4> capacity;
 DeviceWords plans;
 DeviceWords layers;
 DeviceWords jobs;
 DeviceWords outputs;
};
struct DeviceReplySpan {
 u32 maximum;
 u32 code_base;
 u32 code_count;
 u64 begin;
 u64 count;
};
struct DeviceSideExtent { u32 rows; bool admitted; };

struct DeviceBatchRecipient { u64 output; u64 request; u64 ordinal; };
struct DevicePackedBatch {
 address allocation;
 array<DeviceWords,8> input;
 array<u64,4> capacity;
 u32 widest;
 address roots;
 address replies;
 address recipients;
 u64 outputs;
 u64 consumers;
};


extern "C" DevicePackedBatch join_device_graphs(address requests,u64 count) on cpu;
extern "C" void release_device_batch(DevicePackedBatch batch) on cpu;
extern "C" u32 restore_device_reply(DeviceReplySpan span,address rows,u32 count) on cpu;
extern "C" DeviceSideExtent device_layer_sides(DevicePackedBatch batch,u32 lanes) on cpu;
