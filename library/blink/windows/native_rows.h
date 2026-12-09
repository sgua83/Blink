module blink.windows.native_rows;

struct Rows { address data; u64 count; u64 capacity; };

Rows empty_rows() on cpu;
void free_bytes(address bytes) on cpu;
bool reserve_one(inout Rows rows, u64 stride) on cpu requires nonzero(stride);
void shift_rows(Rows rows, u64 index, u64 stride) on cpu;

extern "C" address alloc_bytes(u64 bytes) on cpu;
extern "C" address alloc_zeroed(u64 bytes) on cpu;
extern "C" address realloc_bytes(address data, u64 bytes) on cpu;
extern "C" void copy_bytes(address destination, address source, u64 bytes) on cpu;
extern "C" void zero_bytes(address destination, u64 bytes) on cpu;
extern "C" never abort_memory() on cpu;

extern "C" address scratch_create() on cpu;
extern "C" void scratch_destroy(address arena) on cpu;
extern "C" address scratch_alloc(address arena, u64 bytes) on cpu;
extern "C" address scratch_alloc_zeroed(address arena, u64 bytes) on cpu;
