module bootstrap.private_liveness;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.ordered_tree;
import bootstrap.stage_fusion;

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
extern "C" void private_slots_write(address slots,address output) on cpu;

extern "C" void private_range_live(Span code,address live,Host ir) on cpu requires nonzero(ir.inspect);
extern "C" address private_loop(Span condition,u64 test,Span body,
    address after,address break_live,address continue_live,address exit_live,address empty,Host ir) on cpu
    requires nonzero(ir.inspect);
extern "C" void private_tile_phases(Span code,Host ir,address context,
    cfn<void,address,u64,u64,address> emit,cfn<void,address,address> save) on cpu
    requires nonzero(ir.inspect) requires nonzero(emit) requires nonzero(save);

bool live_has(address slots,TilePrivateSpace space,usize index) on cpu;
void private_instruction(View value,address live,address breaks,address continues,address exits,address empty,Host ir) on cpu requires nonzero(ir.inspect);
