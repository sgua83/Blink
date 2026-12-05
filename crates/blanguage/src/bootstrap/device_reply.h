module bootstrap.device_reply;

struct DeviceReplyState { u64 mutex; u32 result; u32 wake; };
struct DeviceReplySlots { address result; address wake; u64 result_size; u64 wake_size; };
extern "C" bool finish_device_reply(address owner,DeviceReplySlots slots,address result,address wake) on cpu;
extern "C" u32 take_device_reply(address owner,DeviceReplySlots slots,address result,address wake,address prior) on cpu;
