module bootstrap.private_liveness;
import codec.ir_dataflow;

extern "C" void private_range_live(Span code,address live,Host ir) on cpu requires nonzero(ir.inspect);
extern "C" address private_loop(Span condition,u64 test,Span body,
    address after,address break_live,address continue_live,address exit_live,address empty,Host ir) on cpu
    requires nonzero(ir.inspect);
void private_instruction(View value,address live,address breaks,address continues,address exits,address empty,Host ir) on cpu requires nonzero(ir.inspect);

void private_kill(View value,address live,Host ir) on cpu requires nonzero(ir.inspect);
void private_reads(View value,address live,Host ir) on cpu requires nonzero(ir.inspect);
void private_before(Span code,address live,address breaks,address continues,address exits,address empty,Host ir) on cpu
    requires nonzero(ir.inspect);
