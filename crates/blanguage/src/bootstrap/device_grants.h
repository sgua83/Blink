module bootstrap.device_grants;

struct DeviceGrant {
 array<u8,16> uuid;
 u64 index;
 u64 bytes;
 u32 steps;
 u32 lanes;
 u32 by_index;
 u32 byte_limit;
};
struct DeviceGrantList { address grants; u64 count; u32 error; };
extern "C" DeviceGrantList parse_device_grants(address text,u64 length) on cpu;
extern "C" void release_device_grants(address grants) on cpu;
