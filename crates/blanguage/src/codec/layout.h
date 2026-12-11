module codec.layout;

const u32 LAYOUT_DATASET=1;
const u32 LAYOUT_VIEW=2;
const u32 LAYOUT_ARRAY=4;
const u32 LAYOUT_RESULT=8;
const u32 LAYOUT_ENUMERATION=16;
const u32 LAYOUT_CLEANUP=32;
const u32 LAYOUT_FUNCTION=64;
const u32 LAYOUT_VOID=128;
const u32 LAYOUT_VARIANT=256;
const u32 LAYOUT_RECORD=512;

struct LayoutText { address bytes; u64 length; };

struct LayoutComponents {
    address data;
    u64 count;
    u64 stride;
    u64 scalar_offset;
    u64 offset_offset;
};

struct LayoutSlot { u32 scalar; u32 offset; };

struct LayoutNode {
    LayoutText name;
    LayoutText cleanup;
    address array;
    address view;
    address values_data;
    u32 flags;
    u32 size;
    u32 align;
    address arguments_data;
    u64 argument_stride;
    u64 arguments;
    u64 values;
    LayoutComponents components;
    u64 fields;
    u64 variants;
};

LayoutSlot layout_slot(LayoutComponents components, u64 index) on cpu;
u32 layout_value(LayoutNode node, u64 index) on cpu;
address layout_argument(LayoutNode node, u64 index) on cpu;

struct LayoutField { LayoutText name; u32 offset; address value; };
struct LayoutVariant { LayoutText name; u32 discriminant; u32 offset; address value; };

enum LayoutPartKind : u32 {
    Done=0; Value=1; Fields=2; Variants=3; Array=4; View=5; Dataset=6; End=7; Close=8; Release=9;
};
struct LayoutPart { LayoutPartKind kind; address value; usize index; };

enum LayoutNeed : u32 { Done=0; Resolve=1; Release=2; };
struct LayoutRequest { LayoutNeed need; address value; };

struct LayoutOutput {
    address context;
    cfn<void,address,address,u64> append;
};

struct LayoutProgram { LayoutText name; u32 target; u32 uniform_bytes; u64 buffers; u64 uniforms; };
struct LayoutBuffer { LayoutText name; u32 access; u32 stride; u32 count_present; u32 count; address element; };
struct LayoutUniform { LayoutText name; u32 offset; address value; };
struct LayoutInterface {
    cfn<LayoutProgram,address> owner;
    cfn<LayoutBuffer,address,u64> buffer;
    cfn<LayoutUniform,address,u64> uniform;
};

extern "C" void write_value(LayoutOutput output, address value,
    cfn<LayoutNode,address> node, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, cfn<void,address,address> dataset_name) on cpu
    requires nonzero(output.append)
    requires nonzero(node) requires nonzero(field) requires nonzero(variant) requires nonzero(dataset_name);

extern "C" LayoutRequest next_reference(LayoutOutput output, address out,
    cfn<void,address,LayoutPart> push, cfn<LayoutPart,address> pop,
    cfn<LayoutNode,address> node, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, cfn<void,address,address> dataset_name) on cpu
    requires nonzero(output.append)
    requires nonzero(push) requires nonzero(pop)
    requires nonzero(node) requires nonzero(field) requires nonzero(variant) requires nonzero(dataset_name);

extern "C" void resolved_element(LayoutOutput output, address out, address value, u32 repeated,
    cfn<void,address,LayoutPart> push, cfn<LayoutNode,address> node_fn) on cpu
    requires nonzero(output.append) requires nonzero(push) requires nonzero(node_fn);

extern "C" void write_interface(LayoutOutput output, address owner,
    cfn<LayoutNode,address> node, cfn<LayoutField,address,u64> field,
    cfn<LayoutVariant,address,u64> variant, cfn<void,address,address> dataset_name,
    LayoutInterface declaration) on cpu
    requires nonzero(output.append)
    requires nonzero(node) requires nonzero(field) requires nonzero(variant) requires nonzero(dataset_name)
    requires nonzero(declaration.owner) requires nonzero(declaration.buffer) requires nonzero(declaration.uniform);

enum SlotChildKind : u32 { Argument=0; Field=1; Variant=2; Element=3; };
struct SlotChild { address value; u32 offset; };

extern "C" void fill_value_slots(address value, u32 complete,
    cfn<LayoutNode,address> shape, cfn<SlotChild,address,SlotChildKind,usize> child,
    cfn<void,address,usize,usize> prepare, cfn<void,address,address,u32> copy,
    cfn<void,address,u32> payload_word) on cpu
    requires nonzero(shape) requires nonzero(child) requires nonzero(prepare)
    requires nonzero(copy) requires nonzero(payload_word);

extern "C" u32 same_layout(address left, address right,
    cfn<LayoutNode,address> shape, cfn<LayoutField,address,usize> field,
    cfn<LayoutVariant,address,usize> variant, cfn<u32,address,address> contracts_match) on cpu
    requires nonzero(shape) requires nonzero(field) requires nonzero(variant) requires nonzero(contracts_match);

extern "C" void format_execution_argument_error(LayoutOutput output, u32 status,
    LayoutText program_name, LayoutText left_name, LayoutText right_name,
    u64 actual_a, u64 actual_b, u32 has_fixed, u32 fixed_count) on cpu
    requires nonzero(output.append);
