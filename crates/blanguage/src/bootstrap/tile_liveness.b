module bootstrap.tile_liveness;
import codec.ir_dataflow;
import bootstrap.ordered_tree;
import bootstrap.private_slots;
import bootstrap.private_liveness;

bool tile_phase_step(u32 tag) on cpu {
 return tag==OP_TILE_PUBLISH || tag==OP_TILE_COLLECTIVE || tag==OP_TILE_BARRIER;
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct PhaseRows { Span rows; usize capacity; };

void push_phase(inout PhaseRows phases, TilePhaseRow value) on cpu {
    if (phases.rows.count == phases.capacity) {
        let heap = GetProcessHeap();
        let capacity = phases.capacity == 0u64 ? 4u64 : phases.capacity * 2u64;
        let size = capacity * size_of<TilePhaseRow>();
        let data = phases.capacity == 0u64 ? HeapAlloc(heap, 0, size) : HeapReAlloc(heap, 0, phases.rows.data, size);
        if (data == address()) { abort(); }
        phases.rows.data = data;
        phases.capacity = capacity;
    }
    unsafe_position<TilePhaseRow>(node_at(phases.rows, phases.rows.count, 0).data) = value;
    phases.rows.count += 1u64;
}

void order_phases(Span phases) on cpu {
    usize index = 0u64;
    while (index < phases.count / 2u64) {
        let first = node_at(phases, index, 0).data;
        let last = node_at(phases, phases.count - index - 1u64, 0).data;
        let row = unsafe_position<TilePhaseRow>(first);
        unsafe_position<TilePhaseRow>(first) = unsafe_position<TilePhaseRow>(last);
        unsafe_position<TilePhaseRow>(last) = row;
        index += 1u64;
    }
}

TilePhaseRow tile_phase_row(Span code,usize begin,usize end,Span live,Span saved) on cpu {
    Span body=Span(node_at(code,begin,N_INSTRUCTION).data,end-begin,code.stride);
    Node step=end<code.count ? node_at(code,end,N_INSTRUCTION) : Node(address(),0);
    return TilePhaseRow(body,step,live,saved);
}

extern "C" Span build_tile_phases(Span code, Host ir) on cpu requires nonzero(ir.inspect) {
    PhaseRows phases = PhaseRows(Span(address(), 0u64, size_of<TilePhaseRow>()), 0u64);
    Span saved = Span(address(), 0u64, 0u64);
    OrderedTree zero=OrderedTree(address(),0u64,0u64,0u64);
    OrderedTree set=zero;
    let live=address_of(set);
    let empty=address_of(zero);
    u64 index = code.count;
    u64 end = code.count;
    while (index != 0u64) {
        index -= 1u64;
        View value = ir.inspect(node_at(code,index,N_INSTRUCTION));
        if (tile_phase_step(value.tag)) {
            u64 begin = index + 1u64;
            if (end == code.count) {
                Span tail = Span(node_at(code,begin,N_INSTRUCTION).data, code.count - begin, code.stride);
                private_before(tail,live,empty,empty,empty,empty,ir);
            }
            push_phase(phases, tile_phase_row(code,begin,end,private_snapshot(live),saved));
            // The step produces its own results after saving the other live slots.
            private_kill(value,live,ir);
            saved = private_snapshot(live);
            private_reads(value,live,ir);
            end = index;
        } else if (end != code.count) {
            private_instruction(value,live,empty,empty,empty,empty,ir);
        }
    }
    if (end != code.count) {
        push_phase(phases, tile_phase_row(code,0u64,end,private_snapshot(live),saved));
    }
    private_slots_clear(live);
    order_phases(phases.rows);
    return phases.rows;
}

extern "C" void release_tile_phase_rows(Span rows) on cpu {
    usize index=0u64;
    while(index<rows.count){
        TilePhaseRow row=unsafe_position<TilePhaseRow>(node_at(rows,index,0).data);
        release_private_snapshot(row.live_in);
        release_private_snapshot(row.saved);
        index+=1u64;
    }
    if (rows.data != address()) { HeapFree(GetProcessHeap(), 0, rows.data); }
}
