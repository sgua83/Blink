module bootstrap.function_body_types;
import bootstrap.ast_storage;

struct Cursor {u32 phase;u32 flags;u64 index;u64 part;};
struct LocalCursor {u32 phase;};
struct ValueCursor {u32 phase;u64 index;};
struct SeekName {address data;u64 length;};

address binding_at(address base,u64 offset) on cpu;
u64 binding_member(address nodes,Slice list,u64 index) on cpu;
bool binding_name(address source,address stored,Text text,address name,u64 length) on cpu;
bool seek_same_name(SeekName requested,SeekName current) on cpu;
bool numeric_readable(u32 access) on cpu;
