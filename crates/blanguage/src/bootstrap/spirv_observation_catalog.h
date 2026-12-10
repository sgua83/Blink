module bootstrap.spirv_observation_catalog;

struct Words { address data; u64 count; };
struct Text { address bytes; u64 count; };
struct Host {
    address summary;
    address instructions;
    address diagnostic;
    cfn<void,address,address,u64> append;
};
struct ReadOutcome {
    u64 word_offset;
    bool valid;
};
struct BytesOutcome { ReadOutcome decoded; bool partial_word; };

struct Catalog {
    address names;
    address opcodes;
    address logicals;
    address kinds;
    address symbols;
    address selectors;
    address parameters;
    address extensions;
};
struct Syntax {
    u64 first;
    u64 count;
    Text name;
    bool type_definition;
};
struct Logical { u32 kind; u32 quantifier; };
struct NamedKind {
    Text name;
    u64 symbols;
    u64 count;
    u32 mask;
    u64 selectors;
    u64 selector_count;
};

address at(address bytes, u64 offset) on cpu;
address word_location(Words input, u64 index) on cpu;
u32 word(Words input, u64 index) on cpu;
u32 catalog_word(address data, u64 index) on cpu;
Text catalog_text(Catalog catalog, u32 token) on cpu;
u64 catalog_row(address data, u64 width, u64 count, u32 value) on cpu;
Syntax syntax_for(Catalog catalog, u32 opcode) on cpu;
Logical logical_at(Catalog catalog, Syntax syntax, u64 index) on cpu;
NamedKind named_kind(Catalog catalog, u32 kind) on cpu;
Text enum_name(Catalog catalog, NamedKind kind, u32 value) on cpu;
Text extension_name(Catalog catalog, u32 value) on cpu;
u64 spirv_catalog_bytes() on cpu;
Catalog init_spirv_catalog(address base) on cpu;
