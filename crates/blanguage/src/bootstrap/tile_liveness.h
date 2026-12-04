module bootstrap.tile_liveness;
import codec.ir_dataflow;

struct TilePhaseRow { usize begin; usize end; Span live_in; Span saved; };

// Rows are returned in instruction order. Each snapshot is transferred to its
// phase consumer independently of the temporary table.
extern "C" Span build_tile_phases(Span code, Host ir) on cpu requires nonzero(ir.inspect);
extern "C" void release_tile_phase_rows(Span rows) on cpu;
