module codec.module_code_store;
import codec.value_wire;

struct ModBytes {
    address data;
    u64 length;
};

struct ModSectionView {
    ModBytes name;
    ModBytes bytes;
    u32 flags;
    u32 reserved;
    u64 reloc_count;
};

struct ModRelocView {
    u64 offset;
    u64 section;
    u32 value;
    u32 kind;
    u32 is_import;
    u32 reserved;
    ModBytes library;
    ModBytes symbol;
};

struct ModSymbolView {
    ModBytes name;
    u64 section;
    u32 value;
    u32 present;
};

struct ModCombinedSection {
    ModBytes name;
    u64 byte_offset;
    u64 byte_length;
    u64 relocation_count;
    u64 flags;
};

struct ModCombinedSymbol {
    address name;
    u64 name_length;
    u64 section;
    u64 value;
};

struct ModCombinedReloc {
    u64 source;
    u64 slot;
    u64 offset;
    u64 target_kind;
    u64 section;
    u64 value;
    address name;
    u64 name_length;
    u64 kind;
    address library;
    u64 library_length;
};

extern "C" address module_code_empty() on cpu;
extern "C" address module_code_clone(address handle) on cpu;
extern "C" void module_code_drop(address handle) on cpu;
extern "C" u32 module_code_eq(address left, address right) on cpu;

extern "C" u64 module_code_section_count(address handle) on cpu;
extern "C" ModSectionView module_code_section_view(address handle, u64 index) on cpu;
extern "C" ModRelocView module_code_reloc_view(address handle, u64 section_index, u64 reloc_index) on cpu;
extern "C" u64 module_code_symbol_count(address handle) on cpu;
extern "C" ModSymbolView module_code_symbol_at(address handle, u64 index) on cpu;
extern "C" ModSymbolView module_code_lookup_symbol(address handle, ModBytes name) on cpu;

extern "C" void module_code_write(
    address handle,
    address output,
    cfn<void, address, address, u64> append
) on cpu requires nonzero(append);

extern "C" ReadStatus module_code_read(
    Bytes input,
    inout u64 position,
    inout address handle,
    address fail_context,
    cfn<ReadStatus, address, address, u64> fail_utf8
) on cpu requires nonzero(fail_utf8);

extern "C" address module_code_from_combined(
    address sections,
    u64 section_count,
    address bytes,
    address symbols,
    u64 symbol_count,
    address relocs,
    u64 reloc_count
) on cpu;
