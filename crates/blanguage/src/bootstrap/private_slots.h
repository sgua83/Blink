module bootstrap.private_slots;
import codec.ir_dataflow;
import bootstrap.ordered_tree;

enum TilePrivateSpace:u64 { Register=0u64; Local=1u64; };
struct TilePrivateKey { TilePrivateSpace space; usize index; };
TilePrivateKey tile_private_at(Span slots,usize index) on cpu;

FactCursor live_cursor(address slots) on cpu;
address live_next(address slots,address cursor) on cpu;
void live_remove(address slots,TilePrivateKey key) on cpu;
void live_merge(address slots,address source) on cpu;
void live_drain(address slots,address source) on cpu;
void live_assign(address slots,address source) on cpu;
void live_swap(address slots,address source) on cpu;
address live_clone(address slots) on cpu;
void live_drop(address slots) on cpu;
extern "C" u32 live_register(address slots,usize index) on cpu;
extern "C" void private_slots_insert(address slots,TilePrivateKey key) on cpu;
extern "C" void private_slots_clear(address slots) on cpu;
Span private_snapshot(address slots) on cpu;
extern "C" void release_private_snapshot(Span snapshot) on cpu;

bool live_has(address slots,TilePrivateSpace space,usize index) on cpu;
