module bootstrap.device_condition_symbols;
import bootstrap.ordered_tree;

const u32 ABSENT=4294967295;
const u32 INLINE_CODE=2147483648;

struct SourceBuild {
 address names;
 address code_source;
 address atoms;
 address codes;
 OrderedTree keys;
 OrderedTree expressions;
 OrderedTree constants;
 u64 names_count;
 u64 atoms_count;
 u64 codes_count;
};

extern "C" bool valid_graph_scalar(u32 tag) on cpu;
extern "C" u32 graph_name(address names,u64 count,address key) on cpu;
extern "C" bool gather_graph_names(address facts,address names,address counter) on cpu;
extern "C" u64 unique_graph_names(address names,u64 count) on cpu;
extern "C" void append_graph_atoms(address owner,address facts) on cpu;
extern "C" void clear_graph_tables(address owner) on cpu;
extern "C" void sort_graph_atoms(address atoms,u64 count) on cpu;
