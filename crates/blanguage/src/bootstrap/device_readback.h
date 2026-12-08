module bootstrap.device_readback;
import bootstrap.device_batch;

struct DeviceOutput { address data; u32 level; u32 begin; u32 end; u32 count; };
struct DeviceReadbackLayer { u32 rows; u32 begin; u32 count; };
struct DeviceReadback {
 address allocation;
 address outputs;
 address layers;
 address order;
 u32 count;
 u32 levels;
 u32 rows;
 u32 combined;
 u32 last_level;
};
struct DeviceReadbackValue { address rows; u32 count; u32 status; };
extern "C" DeviceReadback plan_device_readback(DevicePackedBatch batch) on cpu;
extern "C" void release_device_readback(DeviceReadback layout) on cpu;
extern "C" DeviceReadbackValue completed_device_value(DeviceOutput output,address rows) on cpu;
