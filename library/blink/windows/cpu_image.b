module blink.windows.cpu_image;
import blink.windows.memory;
import blink.windows.coff;
import blink.windows.native_rows;
import codec.module_code_store;

extern "C" u32 GetLastError() on cpu from "KERNEL32.dll";
extern "C" handle GetCurrentProcess() on cpu from "KERNEL32.dll";
extern "C" u64 VirtualQuery(address base, write MemoryInformation info, u64 size) on cpu
    ensures initialized(info, returned != 0u64) from "KERNEL32.dll";
extern "C" i32 FlushInstructionCache(handle process, address base, u64 size) on cpu from "KERNEL32.dll";
extern "C" u8 RtlAddFunctionTable(address table, u32 count, u64 base) on cpu from "KERNEL32.dll";
extern "C" u8 RtlDeleteFunctionTable(address table) on cpu from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page, u32 flags, address input, i32 bytes,
    address output, i32 capacity) on cpu from "KERNEL32.dll";
extern "C" handle LoadLibraryW(address name) on cpu from "KERNEL32.dll";
extern "C" address GetProcAddress(handle library, address name) on cpu from "KERNEL32.dll";
extern "C" i32 FreeLibrary(handle library) on cpu from "KERNEL32.dll";
extern "C" handle GetStdHandle(u32 std_handle) on cpu from "KERNEL32.dll";
extern "C" i32 WriteFile(handle file, address buffer, u32 bytes, write u32 written,
    address overlapped) on cpu ensures initialized(written, returned != 0) from "KERNEL32.dll";
extern "C" address _create_locale(i32 category, address locale) on cpu from "ucrtbase.dll";
extern "C" void _free_locale(address locale) on cpu from "ucrtbase.dll";
extern "C" i32 __stdio_common_vsprintf(u64 options, address buffer, u64 count,
    address format, address locale, address arguments) on cpu from "ucrtbase.dll";

const u64 PAGE_SIZE = 4096u64;
const u64 U32_MAX = 4294967295u64;
const u64 I32_MAX = 2147483647u64;
const u32 STD_OUTPUT_HANDLE = 4294967285;
const handle INVALID_HANDLE = unsafe_handle(18446744073709551615u64);

struct RuntimeFunction { u32 begin; u32 end; u32 unwind; };
struct ImageOwner { address base; Rows registered; Rows libraries; };
struct ImportSlot { ImageName name; u64 offset; };
struct RootFunction { ReadBytes name; u64 index; };
struct Search { u64 index; bool found; };
struct BoundSymbol { address value; ImageError error; };
struct OpenLibrary { handle value; ImageError error; };
struct ImageLayout {
    u64 code_bytes;
    u64 size;
    u64 table_offset;
    address sections;
    Rows imports;
    Rows keys;
    Rows code;
    Rows roots;
};
struct LayoutResult { ImageLayout layout; ImageError error; };

address offset_at(address start, u64 offset) on cpu {
    return unsafe_address(address_bits(start) + offset);
}

u64 aligned(u64 size, u64 alignment) on cpu {
    return (size + alignment - 1u64) & ~(alignment - 1u64);
}

ImageError failure(ImageFailure kind, u32 detail) on cpu {
    return ImageError(kind, detail, ImageName(ReadBytes(unsafe_address(0u64), 0u64), ReadBytes(unsafe_address(0u64), 0u64)));
}

ImageResult empty_result(ImageError error) on cpu {
    address empty = unsafe_address(0u64);
    return ImageResult(empty, empty, empty, 0u64, 0u64, empty, error);
}

i32 compare_bytes(ReadBytes a, ReadBytes b) on cpu {
    u64 bytes = min(a.length, b.length);
    u64 index = 0u64;
    while (index < bytes) {
        u8 left = unsafe_position<u8>(offset_at(a.bytes, index));
        u8 right = unsafe_position<u8>(offset_at(b.bytes, index));
        if (left != right) { return left < right ? i32(-1) : i32(1); }
        index += 1u64;
    }
    return a.length == b.length ? i32(0) : (a.length < b.length ? i32(-1) : i32(1));
}

i32 compare_imports(ImageName a, ImageName b) on cpu {
    i32 order = compare_bytes(a.library, b.library);
    return order == 0 ? compare_bytes(a.symbol, b.symbol) : order;
}

Search find_import(Rows rows, ImageName name) on cpu {
    u64 low = 0u64;
    u64 high = rows.count;
    while (low < high) {
        u64 middle = low + (high - low) / 2u64;
        ImportSlot slot = unsafe_position<ImportSlot>(offset_at(rows.data, middle * size_of<ImportSlot>()));
        i32 order = compare_imports(slot.name, name);
        if (order == 0) { return Search(middle, true); }
        if (order < 0) { low = middle + 1u64; } else { high = middle; }
    }
    return Search(low, false);
}

bool insert_import(inout Rows rows, u64 index, ImageName name, u64 offset) on cpu {
    if (!reserve_one(rows, size_of<ImportSlot>())) { return false; }
    shift_rows(rows, index, size_of<ImportSlot>());
    unsafe_position<ImportSlot>(offset_at(rows.data, index * size_of<ImportSlot>())) = ImportSlot(name, offset);
    rows.count += 1u64;
    return true;
}

Search find_library(Rows keys, ReadBytes name) on cpu {
    u64 low = 0u64;
    u64 high = keys.count;
    while (low < high) {
        u64 middle = low + (high - low) / 2u64;
        ReadBytes key = unsafe_position<ReadBytes>(offset_at(keys.data, middle * size_of<ReadBytes>()));
        i32 order = compare_bytes(key, name);
        if (order == 0) { return Search(middle, true); }
        if (order < 0) { low = middle + 1u64; } else { high = middle; }
    }
    return Search(low, false);
}

extern "C" NativeLibraryOpen open_native_library(address name, u64 length) on cpu {
    handle none = handle();
    if (length > I32_MAX) { return NativeLibraryOpen(none, 87, 0); }
    // Every UTF-8 byte contributes at most one UTF-16 unit. The last unit starts zero.
    address wide = HeapAlloc(GetProcessHeap(), 8, (length + 1u64) * 2u64);
    if (address_bits(wide) == 0u64) { return NativeLibraryOpen(none, 8, 1); }
    if (length != 0u64 && MultiByteToWideChar(65001, 8, name, i32(length), wide, i32(length)) == 0) {
        u32 error = GetLastError();
        free_bytes(wide);
        return NativeLibraryOpen(none, error, 0);
    }
    handle library = LoadLibraryW(wide);
    u32 error = library == none ? GetLastError() : 0;
    free_bytes(wide);
    return NativeLibraryOpen(library, error, 0);
}

extern "C" NativeLibrarySymbol native_library_symbol(handle library, address nul_name) on cpu {
    address value = GetProcAddress(library, nul_name);
    u32 error = address_bits(value) == 0u64 ? GetLastError() : 0;
    return NativeLibrarySymbol(value, error);
}

extern "C" void release_native_library(handle library) on cpu {
    FreeLibrary(library);
}

OpenLibrary library_for(inout Rows keys, inout Rows libraries, ImageName name) on cpu {
    Search found = find_library(keys, name.library);
    if (found.found) {
        handle library = unsafe_position<handle>(offset_at(libraries.data, found.index * size_of<handle>()));
        return OpenLibrary(library, failure(ImageFailure::None, 0));
    }
    if (!reserve_one(keys, size_of<ReadBytes>()) || !reserve_one(libraries, size_of<handle>())) {
        return OpenLibrary(handle(), failure(ImageFailure::Heap, 8));
    }
    NativeLibraryOpen opened = open_native_library(name.library.bytes, name.library.length);
    if (opened.value == handle()) {
        ImageError error = opened.allocation_failed != 0
            ? failure(ImageFailure::Heap, opened.os_code)
            : ImageError(ImageFailure::Library, opened.os_code, name);
        return OpenLibrary(opened.value, error);
    }
    // The original DLL-name order also determines the final release order.
    shift_rows(keys, found.index, size_of<ReadBytes>());
    shift_rows(libraries, found.index, size_of<handle>());
    unsafe_position<ReadBytes>(offset_at(keys.data, found.index * size_of<ReadBytes>())) = name.library;
    unsafe_position<handle>(offset_at(libraries.data, found.index * size_of<handle>())) = opened.value;
    keys.count += 1u64;
    libraries.count += 1u64;
    return OpenLibrary(opened.value, failure(ImageFailure::None, 0));
}

BoundSymbol bind_external(ImageInput input, inout Rows keys, inout Rows libraries, ImageName name) on cpu
    requires nonzero(input.resource) {
    address empty = unsafe_address(0u64);
    if (compare_bytes(name.library, input.runtime_library) == 0) {
        address value = input.resource(input.context, name.symbol);
        if (address_bits(value) == 0u64) { return BoundSymbol(empty, ImageError(ImageFailure::Resource, 0, name)); }
        return BoundSymbol(value, failure(ImageFailure::None, 0));
    }
    OpenLibrary opened = library_for(keys, libraries, name);
    if (opened.error.kind != ImageFailure::None) { return BoundSymbol(empty, opened.error); }
    u64 index = 0u64;
    while (index < name.symbol.length) {
        if (unsafe_position<u8>(offset_at(name.symbol.bytes, index)) == u8(0)) {
            return BoundSymbol(empty, ImageError(ImageFailure::Nul, 0, name));
        }
        index += 1u64;
    }
    address text = HeapAlloc(GetProcessHeap(), 8, name.symbol.length + 1u64);
    if (address_bits(text) == 0u64) { return BoundSymbol(empty, failure(ImageFailure::Heap, 8)); }
    if (name.symbol.length != 0u64) { RtlMoveMemory(text, name.symbol.bytes, name.symbol.length); }
    NativeLibrarySymbol symbol = native_library_symbol(opened.value, text);
    free_bytes(text);
    if (address_bits(symbol.value) == 0u64) {
        return BoundSymbol(empty, ImageError(ImageFailure::Symbol, symbol.os_code, name));
    }
    return BoundSymbol(symbol.value, failure(ImageFailure::None, 0));
}

u64 section_base(ImageLayout layout, u64 index) on cpu {
    return unsafe_position<u64>(offset_at(layout.sections, index * 8u64));
}

void store_pointer(address field, address value) on cpu {
    u64 bits = address_bits(value);
    RtlMoveMemory(field, address_of(bits), 8u64);
}

address load_pointer(address field) on cpu {
    u64 bits = 0u64;
    // Use byte reads because the original machine-code field may be unaligned.
    u64 index = 0u64;
    while (index < 8u64) {
        bits |= u64(unsafe_position<u8>(offset_at(field, index))) << (index * 8u64);
        index += 1u64;
    }
    return unsafe_address(bits);
}

u64 code_unwind(u64 begin, ImageCode code) on cpu { return aligned(begin + code.bytes.length, 4u64); }

ImageCode code_at(Rows rows, u64 index) on cpu {
    return unsafe_position<ImageCode>(offset_at(rows.data, index * size_of<ImageCode>()));
}

LayoutResult plan_image(ImageInput input) on cpu
    requires nonzero(input.next_code) requires nonzero(input.function_name) {
    ImageLayout layout = ImageLayout(0u64, 0u64, 0u64, unsafe_address(0u64),
        empty_rows(), empty_rows(), empty_rows(), empty_rows());
    u64 cursor = 0u64;
    while (true) {
        ImageCode code = input.next_code(input.context);
        if (code.original == address()) { break; }
        u64 begin = aligned(cursor, 16u64);
        u64 unwind = code_unwind(begin, code);
        if (layout.code.count == U32_MAX || unwind > U32_MAX || code.function_end > U32_MAX) {
            return LayoutResult(layout, failure(ImageFailure::Range, 0));
        }
        if (!reserve_one(layout.code, size_of<ImageCode>())) {
            return LayoutResult(layout, failure(ImageFailure::Heap, 8));
        }
        unsafe_position<ImageCode>(offset_at(layout.code.data, layout.code.count * size_of<ImageCode>())) = code;
        layout.code.count += 1u64;
        cursor = unwind + code.unwind.length;
    }
    layout.code_bytes = cursor;
    if (input.function_count != 0u64) {
        address roots = HeapAlloc(GetProcessHeap(), 0, input.function_count * size_of<RootFunction>());
        if (roots == address()) { return LayoutResult(layout, failure(ImageFailure::Heap, 8)); }
        layout.roots = Rows(roots, input.function_count, input.function_count);
        u64 index = 0u64;
        while (index < input.function_count) {
            ReadBytes name = input.function_name(input.context, index);
            unsafe_position<RootFunction>(offset_at(roots, index * size_of<RootFunction>())) =
                RootFunction(name, input.function_start + index);
            index += 1u64;
        }
        sort_rows<RootFunction>(roots, layout.roots.count, c_function(root_before));
    }
    let section_count = module_code_section_count(input.module_code);
    if (section_count != 0u64) {
        layout.sections = HeapAlloc(GetProcessHeap(), 0, section_count * 8u64);
        if (address_bits(layout.sections) == 0u64) { return LayoutResult(layout, failure(ImageFailure::Heap, 8)); }
    }
    u64 section_index = 0u64;
    while (section_index < section_count) {
        ModSectionView section = module_code_section_view(input.module_code, section_index);
        u32 field = (section.flags >> u32(20)) & u32(15);
        u64 alignment = max(PAGE_SIZE, 1u64 << u64(field == 0 ? 0 : field - 1));
        cursor = aligned(cursor, alignment);
        unsafe_position<u64>(offset_at(layout.sections, section_index * 8u64)) = cursor;
        cursor += section.bytes.length;
        u64 ordinal = 0u64;
        while (ordinal < section.reloc_count) {
            ModRelocView patch = module_code_reloc_view(input.module_code, section_index, ordinal);
            if (patch.is_import != 0) {
                let name = ImageName(ReadBytes(patch.library.data, patch.library.length),
                    ReadBytes(patch.symbol.data, patch.symbol.length));
                Search found = find_import(layout.imports, name);
                if (!found.found && !insert_import(layout.imports, found.index, name, 0u64)) {
                    return LayoutResult(layout, failure(ImageFailure::Heap, 8));
                }
            }
            ordinal += 1u64;
        }
        section_index += 1u64;
    }
    if (input.module_code != address()) { cursor = aligned(cursor, PAGE_SIZE); }
    u64 slot_index = 0u64;
    while (slot_index < layout.imports.count) {
        address slot = offset_at(layout.imports.data, slot_index * size_of<ImportSlot>());
        unsafe_position<ImportSlot>(slot).offset = cursor;
        cursor += 8u64;
        slot_index += 1u64;
    }
    layout.table_offset = aligned(cursor, 4u64);
    layout.size = layout.table_offset + layout.code.count * size_of<RuntimeFunction>();
    return LayoutResult(layout, failure(ImageFailure::None, 0));
}

void copy_code(ImageLayout layout, address base, address table) on cpu {
    u64 cursor = 0u64;
    u64 index = 0u64;
    while (index < layout.code.count) {
        ImageCode code = code_at(layout.code, index);
        u64 begin = aligned(cursor, 16u64);
        u64 unwind = code_unwind(begin, code);
        if (code.bytes.length != 0u64) { RtlMoveMemory(offset_at(base, begin), code.bytes.bytes, code.bytes.length); }
        if (code.unwind.length != 0u64) { RtlMoveMemory(offset_at(base, unwind), code.unwind.bytes, code.unwind.length); }
        unsafe_position<RuntimeFunction>(offset_at(table, index * size_of<RuntimeFunction>())) =
            RuntimeFunction(u32(begin), u32(begin) + u32(code.function_end), u32(unwind));
        cursor = unwind + code.unwind.length;
        index += 1u64;
    }
}

address find_address(ImageInput input, ImageLayout layout, address base, address table, ReadBytes name) on cpu {
    let position = module_code_lookup_symbol(input.module_code, ModBytes(name.bytes, name.length));
    if (position.present != 0) {
        return offset_at(base, section_base(layout, position.section) + u64(position.value));
    }
    // An upper-bound lookup retains the last supplied ordinal for equal root names.
    u64 low = 0u64;
    u64 high = layout.roots.count;
    while (low < high) {
        u64 middle = low + (high - low) / 2u64;
        RootFunction root = unsafe_position<RootFunction>(offset_at(layout.roots.data, middle * size_of<RootFunction>()));
        if (compare_bytes(root.name, name) <= 0) { low = middle + 1u64; }
        else { high = middle; }
    }
    if (low == 0u64) { return address(); }
    RootFunction root = unsafe_position<RootFunction>(offset_at(layout.roots.data, (low - 1u64) * size_of<RootFunction>()));
    if (compare_bytes(root.name, name) != 0) { return address(); }
    RuntimeFunction entry = unsafe_position<RuntimeFunction>(offset_at(table, root.index * size_of<RuntimeFunction>()));
    return offset_at(base, u64(entry.begin));
}

ImageError bind_slots(ImageInput input, inout ImageLayout layout, inout ImageOwner owner) on cpu
    requires nonzero(input.resource) {
    u64 index = 0u64;
    while (index < layout.imports.count) {
        ImportSlot slot = unsafe_position<ImportSlot>(offset_at(layout.imports.data, index * size_of<ImportSlot>()));
        BoundSymbol symbol = bind_external(input, layout.keys, owner.libraries, slot.name);
        if (symbol.error.kind != ImageFailure::None) { return symbol.error; }
        store_pointer(offset_at(owner.base, slot.offset), symbol.value);
        index += 1u64;
    }
    return failure(ImageFailure::None, 0);
}

extern "C" bool unwind_before(address a,address b) on cpu {
    return unsafe_position<RuntimeFunction>(a).begin < unsafe_position<RuntimeFunction>(b).begin;
}

extern "C" bool root_before(address a,address b) on cpu {
    let first = unsafe_position<RootFunction>(a);
    let second = unsafe_position<RootFunction>(b);
    i32 order = compare_bytes(first.name, second.name);
    return order < 0 || (order == 0 && first.index < second.index);
}

void sift_rows<T>(address rows, u64 root, u64 count, cfn<bool,address,address> before) on cpu
    requires nonzero(before) {
    u64 cursor = root;
    while (cursor < count / 2u64) {
        u64 child = cursor * 2u64 + 1u64;
        address child_address = offset_at(rows, child * size_of<T>());
        if (child + 1u64 < count) {
            address right_address = offset_at(child_address, size_of<T>());
            if (before(child_address, right_address)) {
                child += 1u64;
                child_address = right_address;
            }
        }
        address current_address = offset_at(rows, cursor * size_of<T>());
        if (!before(current_address, child_address)) { return; }
        T current = unsafe_position<T>(current_address);
        unsafe_position<T>(current_address) = unsafe_position<T>(child_address);
        unsafe_position<T>(child_address) = current;
        cursor = child;
    }
}

void sort_rows<T>(address rows, u64 count, cfn<bool,address,address> before) on cpu
    requires nonzero(before) {
    u64 root = count / 2u64;
    while (root != 0u64) {
        root -= 1u64;
        sift_rows<T>(rows, root, count, before);
    }
    u64 end = count;
    while (end > 1u64) {
        end -= 1u64;
        address last_address = offset_at(rows, end * size_of<T>());
        T first = unsafe_position<T>(rows);
        unsafe_position<T>(rows) = unsafe_position<T>(last_address);
        unsafe_position<T>(last_address) = first;
        sift_rows<T>(rows, 0u64, end, before);
    }
}

bool unwind_section(ModSectionView section) on cpu {
    array<u8,6> name = ".pdata";
    return compare_bytes(ReadBytes(section.name.data, section.name.length), ReadBytes(address_of(name), 6u64)) == 0;
}

ImageError patch_sections(ImageInput input, ImageLayout layout, address base) on cpu {
    u64 index = 0u64;
    let section_count = module_code_section_count(input.module_code);
    while (index < section_count) {
        ModSectionView section = module_code_section_view(input.module_code, index);
        u64 begin = section_base(layout, index);
        address bytes = offset_at(base, begin);
        if (section.bytes.length != 0u64) { RtlMoveMemory(bytes, section.bytes.data, section.bytes.length); }
        u64 ordinal = 0u64;
        while (ordinal < section.reloc_count) {
            ModRelocView patch = module_code_reloc_view(input.module_code, index, ordinal);
            u64 target = 0u64;
            if (patch.is_import != 0) {
                let name = ImageName(ReadBytes(patch.library.data, patch.library.length),
                    ReadBytes(patch.symbol.data, patch.symbol.length));
                Search found = find_import(layout.imports, name);
                ImportSlot slot = unsafe_position<ImportSlot>(offset_at(layout.imports.data, found.index * size_of<ImportSlot>()));
                target = slot.offset;
            } else {
                target = section_base(layout, patch.section) + u64(patch.value);
            }
            u32 status = apply_relocation(bytes, section.bytes.length, patch.offset, patch.kind,
                address_bits(base), begin + patch.offset, target);
            if (status != 0) {
                ImageFailure problem = status == 1 ? ImageFailure::Relocation
                    : (status == 2 ? ImageFailure::RelocationPosition : ImageFailure::RelocationValue);
                return failure(problem, patch.kind);
            }
            ordinal += 1u64;
        }
        if (unwind_section(section)) {
            u64 count = section.bytes.length / size_of<RuntimeFunction>();
            if (count > U32_MAX) { return failure(ImageFailure::Range, 0); }
            sort_rows<RuntimeFunction>(bytes, count, c_function(unwind_before));
        }
        index += 1u64;
    }
    return failure(ImageFailure::None, 0);
}

u32 write_stdout(address data, u32 length) on cpu {
    handle stdout = GetStdHandle(STD_OUTPUT_HANDLE);
    if (stdout == handle() || stdout == INVALID_HANDLE) { return 0; }
    u32 written;
    if (WriteFile(stdout, data, length, written, unsafe_address(0u64)) == 0) { return 0; }
    return written == length ? 1 : 0;
}

u32 write_unsigned(u64 value, bool negative) on cpu {
    array<u8,24> text = array<u8,24>(u8(0));
    u32 cursor = 23;
    text[23] = u8(10);
    u64 remaining = value;
    while (cursor > 1) {
        cursor -= 1;
        text[cursor] = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
        if (remaining == 0u64) { break; }
    }
    if (negative) {
        cursor -= 1;
        text[cursor] = u8(45);
    }
    return write_stdout(offset_at(address_of(text[0]), u64(cursor)), 24 - cursor);
}

extern "C" u32 print_u32(u32 value) on cpu {
    return write_unsigned(u64(value), false);
}

extern "C" u32 print_i32(i32 value) on cpu {
    bool negative = value < i32(0);
    u64 magnitude = negative ? u64(i64(0) - i64(value)) : u64(value);
    return write_unsigned(magnitude, negative);
}

extern "C" u32 print_u64(u64 value) on cpu {
    return write_unsigned(value, false);
}

extern "C" u32 print_i64(i64 value) on cpu {
    if (value < i64(0)) {
        u64 magnitude = u64(i64(0) - (value + i64(1))) + 1u64;
        return write_unsigned(magnitude, true);
    }
    return write_unsigned(u64(value), false);
}

extern "C" u32 print_bool(u32 value) on cpu {
    if (value != 0) {
        array<u8,5> text = "true\n";
        return write_stdout(address_of(text[0]), 5);
    }
    array<u8,6> text = "false\n";
    return write_stdout(address_of(text[0]), 6);
}

extern "C" u32 print_float(u64 bits, u32 width) on cpu {
    f64 value = width == 64 ? bitcast_f64(bits) : f64(bitcast_f32(u32(bits)));
    array<u8,2> c_locale = array<u8,2>(u8(67), u8(0));
    address locale = _create_locale(i32(4), address_of(c_locale[0]));
    if (address_bits(locale) == 0u64) { return 0; }
    array<u8,32> text = array<u8,32>(u8(0));
    array<u8,7> wide_format = array<u8,7>(u8(37), u8(46), u8(49), u8(55), u8(103), u8(10), u8(0));
    array<u8,6> narrow_format = array<u8,6>(u8(37), u8(46), u8(57), u8(103), u8(10), u8(0));
    address format = width == 64 ? address_of(wide_format[0]) : address_of(narrow_format[0]);
    i32 count = __stdio_common_vsprintf(2u64, address_of(text[0]), 32u64, format, locale, address_of(value));
    _free_locale(locale);
    if (count < i32(0) || u32(count) >= 32) { return 0; }
    return write_stdout(address_of(text[0]), u32(count));
}

address print_service(u32 scalar) on cpu {
    if (scalar == 1 || scalar == 7 || scalar == 9) { return function_address(c_function(print_u32)); }
    if (scalar == 2 || scalar == 8 || scalar == 10) { return function_address(c_function(print_i32)); }
    if (scalar == 4) { return function_address(c_function(print_u64)); }
    if (scalar == 5) { return function_address(c_function(print_i64)); }
    if (scalar == 3) { return function_address(c_function(print_bool)); }
    return function_address(c_function(print_float));
}

ImageError patch_code(ImageInput input, inout ImageLayout layout, inout ImageOwner owner, address table) on cpu
    requires nonzero(input.code_patch)
    requires nonzero(input.resource) {
    u64 index = 0u64;
    while (index < layout.code.count) {
        ImageCode code = code_at(layout.code, index);
        RuntimeFunction row = unsafe_position<RuntimeFunction>(offset_at(table, index * size_of<RuntimeFunction>()));
        u64 ordinal = 0u64;
        while (ordinal < code.patch_count) {
            CodePatch patch = input.code_patch(code.original, ordinal);
            address value = unsafe_address(0u64);
            if (patch.target == ImageTarget::Root) {
                value = find_address(input, layout, owner.base, table, patch.name.symbol);
                if (address_bits(value) == 0u64) { return ImageError(ImageFailure::Function, 0, patch.name); }
            } else if (patch.target == ImageTarget::External) {
                Search found = find_import(layout.imports, patch.name);
                if (found.found) {
                    ImportSlot slot = unsafe_position<ImportSlot>(offset_at(layout.imports.data, found.index * size_of<ImportSlot>()));
                    value = load_pointer(offset_at(owner.base, slot.offset));
                } else {
                    BoundSymbol symbol = bind_external(input, layout.keys, owner.libraries, patch.name);
                    if (symbol.error.kind != ImageFailure::None) { return symbol.error; }
                    value = symbol.value;
                    if (!insert_import(layout.imports, found.index, patch.name, u64(row.begin) + patch.offset)) {
                        return failure(ImageFailure::Heap, 8);
                    }
                }
            } else {
                value = print_service(patch.scalar);
            }
            store_pointer(offset_at(owner.base, u64(row.begin) + patch.offset), value);
            ordinal += 1u64;
        }
        index += 1u64;
    }
    return failure(ImageFailure::None, 0);
}

u32 section_protection(u32 flags) on cpu {
    u32 access = flags & u32(0xe0000000);
    if (access == u32(0xe0000000) || access == u32(0xa0000000)) { return 0x40; }
    if (access == u32(0x60000000)) { return 0x20; }
    if (access == u32(0x20000000)) { return 0x10; }
    if (access == u32(0xc0000000) || access == u32(0x80000000)) { return 0x04; }
    if (access == u32(0x40000000)) { return 0x02; }
    return 0x01;
}

ImageError protect_pages(address base, u64 begin, u64 length, u32 protection) on cpu {
    if (length != 0u64) {
        u32 previous;
        if (VirtualProtect(offset_at(base, begin), length, protection, previous) == 0) {
            return failure(ImageFailure::Windows, GetLastError());
        }
    }
    return failure(ImageFailure::None, 0);
}

ImageError protect_image(ImageInput input, ImageLayout layout, address base) on cpu {
    ImageError result = protect_pages(base, 0u64, layout.code_bytes, 0x20);
    if (result.kind != ImageFailure::None) { return result; }
    u64 end = aligned(layout.code_bytes, PAGE_SIZE);
    u64 index = 0u64;
    let section_count = module_code_section_count(input.module_code);
    while (index < section_count) {
        ModSectionView section = module_code_section_view(input.module_code, index);
        if (section.bytes.length != 0u64) {
            u64 begin = section_base(layout, index);
            result = protect_pages(base, end, begin - end, 0x02);
            if (result.kind != ImageFailure::None) { return result; }
            result = protect_pages(base, begin, section.bytes.length, section_protection(section.flags));
            if (result.kind != ImageFailure::None) { return result; }
            end = aligned(begin + section.bytes.length, PAGE_SIZE);
        }
        index += 1u64;
    }
    if (end < layout.size) {
        result = protect_pages(base, end, layout.size - end, 0x02);
        if (result.kind != ImageFailure::None) { return result; }
    }
    if (FlushInstructionCache(GetCurrentProcess(), base, layout.size) == 0) {
        return failure(ImageFailure::Windows, GetLastError());
    }
    return failure(ImageFailure::None, 0);
}

ImageError add_unwind(inout ImageOwner owner, address table, u32 count) on cpu {
    if (count != 0) {
        if (!reserve_one(owner.registered, 8u64)) { return failure(ImageFailure::Heap, 8); }
        if (RtlAddFunctionTable(table, count, address_bits(owner.base)) == u8(0)) {
            return failure(ImageFailure::Unwind, 0);
        }
        unsafe_position<address>(offset_at(owner.registered.data, owner.registered.count * 8u64)) = table;
        owner.registered.count += 1u64;
    }
    return failure(ImageFailure::None, 0);
}

ImageError register_unwind(ImageInput input, ImageLayout layout, inout ImageOwner owner, address table) on cpu {
    ImageError result = add_unwind(owner, table, u32(layout.code.count));
    if (result.kind != ImageFailure::None) { return result; }
    u64 index = 0u64;
    let section_count = module_code_section_count(input.module_code);
    while (index < section_count) {
        ModSectionView section = module_code_section_view(input.module_code, index);
        if (unwind_section(section)) {
            result = add_unwind(owner, offset_at(owner.base, section_base(layout, index)),
                u32(section.bytes.length / size_of<RuntimeFunction>()));
            if (result.kind != ImageFailure::None) { return result; }
        }
        index += 1u64;
    }
    return result;
}

extern "C" void release_image(address owner) on cpu {
    ImageOwner image = unsafe_position<ImageOwner>(owner);
    u64 table_index = 0u64;
    while (table_index < image.registered.count) {
        address table = unsafe_position<address>(offset_at(image.registered.data, table_index * 8u64));
        RtlDeleteFunctionTable(table);
        table_index += 1u64;
    }
    if (address_bits(image.base) != 0u64) { VirtualFree(image.base, 0u64, 0x8000); }
    u64 library_index = 0u64;
    while (library_index < image.libraries.count) {
        handle library = unsafe_position<handle>(offset_at(image.libraries.data, library_index * size_of<handle>()));
        release_native_library(library);
        library_index += 1u64;
    }
    free_bytes(image.registered.data);
    free_bytes(image.libraries.data);
    free_bytes(owner);
}

ImageError load_contents(ImageInput input, inout ImageLayout layout, inout ImageOwner owner, address table) on cpu
    requires nonzero(input.code_patch)
    requires nonzero(input.resource) {
    copy_code(layout, owner.base, table);
    ImageError result = bind_slots(input, layout, owner);
    if (result.kind != ImageFailure::None) { return result; }
    result = patch_sections(input, layout, owner.base);
    if (result.kind != ImageFailure::None) { return result; }
    result = patch_code(input, layout, owner, table);
    if (result.kind != ImageFailure::None) { return result; }
    result = protect_image(input, layout, owner.base);
    if (result.kind != ImageFailure::None) { return result; }
    return register_unwind(input, layout, owner, table);
}

ImageResult load_planned(ImageInput input, inout ImageLayout layout) on cpu
    requires nonzero(input.code_patch)
    requires nonzero(input.resource) {
    address allocation = HeapAlloc(GetProcessHeap(), 0, size_of<ImageOwner>());
    if (address_bits(allocation) == 0u64) { return empty_result(failure(ImageFailure::Heap, 8)); }
    address base = VirtualAlloc(unsafe_address(0u64), layout.size, 0x3000, 0x04);
    if (address_bits(base) == 0u64) {
        u32 error = GetLastError();
        free_bytes(allocation);
        return empty_result(failure(ImageFailure::Windows, error));
    }
    ImageOwner owner = ImageOwner(base, empty_rows(), empty_rows());
    address table = offset_at(base, layout.table_offset);
    ImageError result = load_contents(input, layout, owner, table);
    unsafe_position<ImageOwner>(allocation) = owner;
    if (result.kind != ImageFailure::None) {
        release_image(allocation);
        return empty_result(result);
    }
    array<u8,20> count_name = "__blink_module_count";
    address count = find_address(input, layout, base, table, ReadBytes(address_of(count_name), 20u64));
    u64 factories_count = 0u64;
    address factories = address();
    if (count != address()) {
        factories_count = unsafe_position<u64>(count);
        if (factories_count != 0u64) {
            array<u8,24> factory_name = "__blink_module_factories";
            factories = find_address(input, layout, base, table, ReadBytes(address_of(factory_name), 24u64));
        }
    }
    return ImageResult(allocation, base, table, layout.code.count, factories_count, factories, result);
}

extern "C" ImageResult load_image(ImageInput input) on cpu
    requires nonzero(input.next_code) requires nonzero(input.function_name) requires nonzero(input.code_patch)
    requires nonzero(input.resource) {
    LayoutResult plan = plan_image(input);
    ImageResult result = empty_result(plan.error);
    if (plan.error.kind == ImageFailure::None && (plan.layout.code.count != 0u64 || input.module_code != address())) {
        result = load_planned(input, plan.layout);
    }
    free_bytes(plan.layout.sections);
    free_bytes(plan.layout.imports.data);
    free_bytes(plan.layout.keys.data);
    free_bytes(plan.layout.roots.data);
    free_bytes(plan.layout.code.data);
    return result;
}

extern "C" MemoryResult query_image_memory(address entry) on cpu {
    MemoryInformation info;
    if (VirtualQuery(entry, info, size_of<MemoryInformation>()) != 0u64) { return MemoryResult(info, 0); }
    u32 error = GetLastError();
    address empty = unsafe_address(0u64);
    return MemoryResult(MemoryInformation(empty, empty, 0, u16(0), 0u64, 0, 0, 0), error);
}
