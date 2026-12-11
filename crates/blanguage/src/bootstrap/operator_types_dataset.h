module bootstrap.operator_types_dataset;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.c_function;
import bootstrap.operator_types_core;

extern "C" u32 fixed_index_holds_base(u32 value_borrows,u32 application_element) on cpu;
enum FixedProjectionKind:u32 { Components=0; Vector=1; Array=2; };
struct FixedIndexShape {
    usize width; u32 place; u32 array; u32 value_uniform; u32 index_uniform;
    u32 constant_present; u32 constant_value;
};
struct FixedProjection { usize first; usize end; FixedProjectionKind kind; u32 valid; u32 uniform; };
extern "C" FixedProjection plan_fixed_index(FixedIndexShape shape, address context,
    cfn<u32,address> ensures memory(read) in_bounds, cfn<void,address> observe) on cpu
    requires nonzero(in_bounds) requires nonzero(observe);
struct FixedArrayAddress {
    u32 element_size;
    u32 alignment;
    u32 first_word;
    u32 nested;
    usize parent_offset;
};
extern "C" usize fixed_array_address(FixedArrayAddress layout, NativeEmitter code, Span components, address words,
    address index, cfn<usize,address,address,u32> scale_index) on cpu
    requires nonzero(layout.alignment) requires nonzero(code.reg) requires nonzero(code.emit)
    requires nonzero(scale_index);
extern "C" void local_vector_words(address slots, usize count, usize start, address words, Span component_words) on cpu;
extern "C" usize join_vector_offset(u32 nested, usize parent, usize relative, NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
enum ComponentChoiceKind:u32 { Values=0; Offsets=1; Addresses=2; };
struct ComponentChoice { u32 key; array<usize,2> registers; };
struct SelectedComponents { array<usize,2> registers; };
extern "C" SelectedComponents select_indexed_components(NativeEmitter code, u8 scalar, usize index,
    ComponentChoiceKind kind, address data, usize count) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
struct IndexedReference { array<usize,2> registers; usize zero; };
extern "C" IndexedReference select_indexed_reference(NativeEmitter code, usize index, u32 byte,
    address choices, usize count) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit);
extern "C" u32 indexed_local_byte(usize first_slot, usize storage_start, u32 byte, Span component_words) on cpu;
struct PlaceComponents { address indices; usize count; };
extern "C" void project_component_selection(PlaceComponents components,address context,cfn<void,address,usize> emit) on cpu
    requires nonzero(emit);
extern "C" void project_component_bytes(address source, usize stride, PlaceComponents components, address output) on cpu;
enum DatasetAddressOrigin:u32 { Root=0; Offset=1; Layout=2; Write=3; Field=4; BorrowStride=5; Element=6; };
struct DatasetAddressIr {
    address builder;
    address state;
    address output;
    cfn<usize,address,u8> reg;
    cfn<void,address,DatasetAddressOrigin,address> emit;
};
struct DatasetAddressPair { array<usize,2> registers; u32 valid; };
struct DatasetWriteComponent { u32 word; u32 bytes; };
struct DatasetAddressHost {
    DatasetAddressIr ir;
    address access;
    cfn<u32,address> cpu_source;
    cfn<DatasetAddressPair,address,usize,u32,usize,usize> acquire;
};
struct DatasetMemoryInput {
    usize handle; usize row; usize relative; usize stride; usize field;
    u32 declared_stride; u32 direct; u32 write; u32 projected; u32 indexed;
};
struct DatasetMemoryAddress { array<usize,2> registers; usize index; u32 stride; u32 valid; };
extern "C" DatasetAddressPair generate_dataset_root(usize root, u32 direct, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit)
    requires nonzero(host.cpu_source) requires nonzero(host.acquire);
extern "C" SelectedComponents generate_dataset_offset(SelectedComponents base, usize index, usize stride,
    usize field, DatasetAddressIr ir) on cpu requires nonzero(ir.reg) requires nonzero(ir.emit);
extern "C" DatasetMemoryAddress generate_dataset_memory(DatasetMemoryInput input, DatasetAddressHost host,
    address component_context, cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.reg) requires nonzero(host.ir.emit) requires nonzero(host.cpu_source)
    requires nonzero(host.acquire) requires nonzero(component);
enum DatasetStoreResult:u32 { Complete=0; Duplicate=1; Access=2; };
struct DomainWriteRegion { u32 start; u32 end; };
extern "C" void project_domain_write(Span fields, Host dataflow, address regions, usize region_count,
    u32 root_offset, address context, cfn<void,address,usize,u32> selected) on cpu
    requires nonzero(dataflow.inspect) requires nonzero(selected);
struct DatasetIoExtent { usize fields; usize words; usize values; };
extern "C" void generate_application_loads(DatasetMemoryInput input, address words, DatasetIoExtent extent,
    DatasetAddressHost memory, address load_context,
    cfn<void,address,DatasetMemoryAddress,usize,u32> load) on cpu
    requires nonzero(memory.ir.reg) requires nonzero(memory.ir.emit) requires nonzero(memory.cpu_source)
    requires nonzero(memory.acquire) requires nonzero(load);
extern "C" DatasetStoreResult generate_application_stores(DatasetMemoryInput input, address words,
    Span components, Host dataflow, DatasetIoExtent extent, DatasetAddressHost memory,
    address store_context, cfn<void,address,DatasetMemoryAddress,usize,usize,u32> store) on cpu
    requires nonzero(dataflow.inspect) requires nonzero(memory.ir.reg) requires nonzero(memory.ir.emit)
    requires nonzero(memory.cpu_source) requires nonzero(memory.acquire) requires nonzero(store);
enum DatasetDescriptorKind:u32 { Domain=0; Handle=1; Address=2; };
struct DatasetDescriptorAbi {
    array<u32,4> offsets; u32 size; u32 alignment; u32 count; DatasetDescriptorKind kind; array<u8,4> scalars;
};
extern "C" DatasetDescriptorAbi dataset_descriptor_abi(u32 access, u32 invocation, u32 domain_argument) on cpu;
enum DatasetLayoutValueKind:u32 { Existing=0; Constant=1; Field=2; };
struct DatasetLayoutValue { usize reg; u32 bits; DatasetLayoutValueKind kind; };
struct DatasetFieldInput {
    usize stride; usize offset; u32 size; u32 alignment; u32 field; u32 projected; u32 with_stride;
};
struct DatasetFields { DatasetLayoutValue stride; DatasetLayoutValue offset; };
extern "C" DatasetFields generate_dataset_fields(DatasetFieldInput input, DatasetAddressIr ir) on cpu
    requires nonzero(input.alignment) requires nonzero(ir.reg) requires nonzero(ir.emit);
struct DatasetDescriptorInput {
    usize root; usize length; usize stride; usize offset;
    u32 root_wide; u32 stride_wide; u32 needs_root_wide; u32 needs_stride_wide;
};
struct DatasetStorageRoot { usize reg; u32 valid; };
struct DatasetDescriptor { array<usize,4> registers; u32 valid; };
extern "C" DatasetDescriptor generate_dataset_descriptor(DatasetDescriptorInput input, DatasetAddressIr ir,
    address storage_context, cfn<DatasetStorageRoot,address> storage_root) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit) requires nonzero(storage_root);
extern "C" SelectedComponents generate_dataset_stride_words(usize stride, DatasetAddressIr ir) on cpu
    requires nonzero(ir.reg) requires nonzero(ir.emit);
enum ApplicationIndexStep:u32 {
    Start=0; Cpu=1; Hold=2; Evaluate=3; Release=4; Validate=5; Bounds=6; ElementKind=7;
    Observe=8; Expression=9; Normalize=10; Place=11; End=12;
};
struct ApplicationIndexFacts { u32 present; u32 owns; u32 expression; };
extern "C" ApplicationIndexStep application_index_step(ApplicationIndexStep previous, ApplicationIndexFacts facts) on cpu;
struct ApplicationElementStride { usize stride; usize offset; u32 declared; u32 parameter; };
extern "C" ApplicationElementStride application_element_stride(u32 root_size, u32 alignment, u32 parameter,
    usize stride, usize offset) on cpu requires nonzero(alignment);
extern "C" void application_field_words(u32 field, Span components, Host dataflow, address output) on cpu
    requires nonzero(dataflow.inspect);
