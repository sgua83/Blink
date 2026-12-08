module bootstrap.ordered_tree;

struct OrderedTree { address records; u64 root; u64 count; u64 capacity; };
struct OrderedNode { u64 left; u64 right; u64 parent; u64 height; };
address ordered_tree_prepare(address owner,u64 stride) on cpu requires nonzero(stride);
void ordered_tree_copy(address original,address output,u64 stride) on cpu;
void ordered_tree_publish(address owner,u64 stride,u64 parent,i32 order) on cpu;
u64 ordered_tree_first(OrderedTree tree,u64 stride) on cpu;
u64 ordered_tree_next(OrderedTree tree,u64 stride,u64 current) on cpu;
struct FactCursor { u64 front; u64 back; };

struct OrderedPlace { address entry; u64 parent; i32 order; };
extern "C" OrderedPlace ordered_tree_seek(address owner,u64 stride,address key,cfn<i32,address,address> compare) on cpu
    requires nonzero(compare);
OrderedPlace ordered_tree_seek_next(address owner,u64 stride,address key,
    inout u64 position,cfn<i32,address,address> compare) on cpu
    requires nonzero(stride) requires nonzero(compare);
extern "C" address ordered_tree_insert_slot(address owner,u64 stride,u64 parent,i32 order) on cpu
    requires nonzero(stride);
extern "C" void ordered_tree_erase_slot(address owner,u64 stride,address entry) on cpu
    requires nonzero(stride);
extern "C" void ordered_tree_retain_owned(address owner,u64 stride,address context,cfn<u32,address,address> retain) on cpu
    requires nonzero(retain);
extern "C" void ordered_tree_clone_owned(address original,address output,u64 stride,address context,
    cfn<void,address,address,address> clone) on cpu
    requires nonzero(clone);
extern "C" FactCursor ordered_tree_cursor(address owner,u64 stride) on cpu;
extern "C" address ordered_tree_step(address owner,u64 stride,address cursor,u32 reverse) on cpu;

extern "C" void fact_tree_clear(address owner) on cpu;
void ordered_tree_reset(address owner) on cpu;

extern "C" i32 ordered_tree_compare(address left,address right,u64 stride,
    cfn<i32,address,address> compare) on cpu requires nonzero(compare);

address ordered_tree_row(address records,u64 stride,u64 index) on cpu;
u64 ordered_tree_extremum(address records,u64 stride,u64 start,bool reverse) on cpu;
u64 ordered_tree_neighbor(address records,u64 stride,u64 start,bool reverse) on cpu;
void ordered_tree_resize(address owner,OrderedTree tree,u64 stride,u64 capacity) on cpu;
void ordered_tree_grow(address owner,OrderedTree tree,u64 bytes,u64 required) on cpu requires nonzero(bytes);
u64 ordered_tree_erase_index(address owner,u64 stride,u64 erased) on cpu;
struct LinkedTree { u64 root; u64 height; };
LinkedTree ordered_tree_link_sorted(address records,u64 stride,u64 first,u64 count,u64 parent) on cpu;

struct HashSlot { u64 key; u64 value; };
struct HashTable { address entries; u64 count; u64 capacity; };
void hash_table_grow(address owner,bool hashed) on cpu;
u64 hash_table_find(address owner,u64 key) on cpu;
u64 hash_table_bind(address owner,u64 key,u64 value) on cpu;
void hash_table_drop(address owner) on cpu;
