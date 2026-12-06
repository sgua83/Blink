module bootstrap.plugin_json;
import blink.windows.path_core;

enum JsonKind : u32 { Invalid=0; Null=1; Boolean=2; Number=3; String=4; Array=5; Object=6; };
struct JsonText { address bytes; usize length; };
struct JsonValue { JsonKind kind; usize first; usize end; };
struct JsonMember { JsonValue name; JsonValue value; };

JsonValue document(JsonText text) on cpu;
bool equal_ascii<const N:u32>(JsonText text,JsonValue value,read array<u8,N> spelling) on cpu;
JsonMember next_member(JsonText text,inout usize at) on cpu;
JsonValue next_element(JsonText text,inout usize at) on cpu;
bool equal_units(JsonText text,JsonValue value,UnitSpan units) on cpu;
result<NativePath,u32> string_units(JsonText text,JsonValue value) on cpu;
result<u64,usize> unsigned_value(JsonText text,JsonValue value) on cpu;
