module bootstrap.coff_format;
import bootstrap.bindings;

// Windows x64 C ABI; all borrowed-view fields occupy eight bytes.
const u64 SYMBOL_BYTES=80u64;
const u64 COFF_RELOCATION_RECORD_BYTES=10u64;
struct CoffSection {
    address name;u64 name_length;u64 byte_length;u64 flags;
    u64 relocation_count;u64 uninitialized;u64 offset;u64 relocation_offset;
    address relocations;address associated;u64 associated_count;u64 owner;u64 symbol;
    address body;u64 body_kind;
};
struct CoffSymbol {
    address name;u64 name_length;u64 section;u64 value;
    u64 function;u64 external;u64 auxiliary;u64 owner;u64 generated;u64 source;
};
struct CoffInput {address sections;u64 section_count;address symbols;u64 symbol_count;};
struct CoffLayout {u64 length;u64 symbols;u64 strings;u64 symbol_count;u32 error;};
struct CoffBindingSource {
    address module_name;u64 module_name_length;address sections;address nodes;u64 names_root;u64 imports_root;
    cfn<BindingRelocation,address,u64> read_relocation;
};

struct CoffPlan {CoffInput input;CoffLayout layout;CoffBindingSource binding;};

extern "C" u32 needs_body(u64 flags,u64 relocation_count) on cpu;

extern "C" u64 relocation_symbol(read CoffBindingSource binding,u64 index,u64 relocation) on cpu;

CoffSection section_at(address sections,u64 index) on cpu;
void section_put(address sections,u64 index,CoffSection value) on cpu;
CoffSymbol symbol_at(CoffInput input,u64 index) on cpu;
CoffLayout layout(CoffInput input) on cpu;
void put(address output,u64 at,u32 value) on cpu;
void le16(address output,u64 at,u64 value) on cpu;
void le32(address output,u64 at,u64 value) on cpu;
void zero(address output,u64 at,u64 length) on cpu;
void copy(address output,u64 at,address bytes,u64 length) on cpu;
u8 name_byte(address name,u64 index) on cpu;
BindingRelocation relocation_at(cfn<BindingRelocation,address,u64> read_relocation,address relocations,u64 index) on cpu;
BindingKey reference_key(BindingRelocation value) on cpu;
u64 bound_symbol(BindingForest forest,address sections,BindingRelocation value) on cpu;
