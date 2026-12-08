module bootstrap.tile_liveness;
import codec.ir_dataflow;

struct TilePhaseRow { Span code; Node step; Span live_in; Span saved; };

// The phase table owns its snapshots and borrows the original code.
extern "C" Span build_tile_phases(Span code, Host ir) on cpu requires nonzero(ir.inspect);
extern "C" void release_tile_phase_rows(Span rows) on cpu;
