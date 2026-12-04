module blink.windows.native_rows;

struct Rows { address data; u64 count; u64 capacity; };

Rows empty_rows() on cpu;
void free_bytes(address bytes) on cpu;
bool reserve_one(inout Rows rows, u64 stride) on cpu requires nonzero(stride);
void shift_rows(Rows rows, u64 index, u64 stride) on cpu;
