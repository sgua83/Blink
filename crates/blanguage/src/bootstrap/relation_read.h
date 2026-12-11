module bootstrap.relation_read;
import bootstrap.relation_graph;
import bootstrap.compiled_relation;

extern "C" u32 relation_replay_read(address store, address plan_ptr, usize from_id,
    address read_origin, u32 read_word, address read_position, address path, usize frame,
    address out_sources, inout address earlier, address cached_location, address host_ptr) on cpu;
