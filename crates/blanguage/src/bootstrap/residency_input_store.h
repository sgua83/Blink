module bootstrap.residency_input_store;
import blink.windows.native_rows;
import codec.value_wire;

enum ResidencyInputPart:u32 { Field=0; Family=1; Selected=2; };
enum ResidencyInputMode:u32 { Family=0; Model=1; FamilyModel=2; ScopedModel=3; };
enum ResidencyTarget:u32 { Compute=0; Cpu=1; Gpu=2; };

// Matches #[repr(C, u32)] enum Part { Field(usize)=0, Elements=1, Selected(OptionalSelector)=2 } (112 bytes, align 16).
struct ResidencyPart {
    u32 tag;
    u32 pad0;
    u64 pad1;
    u64 first;
    u64 pad2;
    array<u64, 10> selector;
};

struct ResidencyInput {
    u64 parameter;
    Rows fields;
};

extern "C" i32 residency_part_compare(address left, address right) on cpu;
extern "C" void residency_part_write(address source, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus residency_part_read(Bytes input, inout u64 position, address output) on cpu;
extern "C" void residency_part_element_index(u64 ordinal, address output) on cpu;

extern "C" void residency_parts_drop(address rows_ptr) on cpu;
extern "C" void residency_parts_clone(address source_ptr, address output_ptr) on cpu;
extern "C" void residency_parts_push(address rows_ptr, address part) on cpu;
extern "C" void residency_parts_extend(address rows_ptr, address parts, u64 count) on cpu;
extern "C" void residency_parts_truncate(address rows_ptr, u64 count) on cpu;
extern "C" i32 residency_parts_compare(address left_data, u64 left_count, address right_data, u64 right_count) on cpu;
extern "C" u64 residency_parts_project(address parts, u64 count, ResidencyInputMode mode, u64 base, address output_rows) on cpu;

extern "C" void residency_input_drop(address input) on cpu;
extern "C" void residency_input_clone(address source, address output) on cpu;
extern "C" i32 residency_input_compare(address left, address right) on cpu;
extern "C" u64 residency_input_depth(address parts, u64 count) on cpu;
extern "C" u32 residency_input_starts_with(address value_ptr, address prefix_ptr) on cpu;
extern "C" void residency_input_write(address source, address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" ReadStatus residency_input_read(Bytes input, inout u64 position, address output) on cpu;
