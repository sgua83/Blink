module bootstrap.operator_types_dataset;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.c_function;
import bootstrap.operator_types_core;

u32 impl_fixed_index_holds_base(u32 value_borrows,u32 application_element) on cpu;
enum FixedProjectionKind:u32 { Components=0; Vector=1; Array=2; };
struct FixedIndexShape { usize width; u32 place; u32 array; u32 value_uniform; u32 index_uniform; };
struct FixedProjection { usize first; usize end; FixedProjectionKind kind; u32 valid; u32 uniform; };
struct FixedIndexValue { u32 present; u32 value; };
struct FixedIndexHost {
    address context;
    cfn<u32,address> ensures memory(read) in_bounds;
    cfn<void,address> observe;
    cfn<FixedIndexValue,address> ensures memory(read) constant;
};
FixedProjection impl_plan_fixed_index(FixedIndexShape shape, FixedIndexHost host) on cpu
    requires nonzero(host.in_bounds) requires nonzero(host.observe) requires nonzero(host.constant);
struct FixedArrayAddress {
    u32 element_size;
    u32 alignment;
    u32 first_word;
    u32 nested;
    usize parent_offset;
    usize component_count;
};
struct FixedArrayEmitter {
    address context;
    cfn<usize,address,u32> scale_index;
    cfn<usize,address,usize,usize> add_offset;
    cfn<u32,address,usize> component_offset;
    cfn<void,address,u32> append_word;
};
usize impl_fixed_array_address(FixedArrayAddress layout, FixedArrayEmitter emitter) on cpu
    requires nonzero(layout.alignment) requires nonzero(emitter.scale_index) requires nonzero(emitter.add_offset)
    requires nonzero(emitter.component_offset) requires nonzero(emitter.append_word);
void impl_local_vector_words(address slots, usize count, usize start, address words,
    address context, cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word);
usize impl_join_vector_offset(u32 nested, usize parent, usize relative,
    address context,cfn<usize,address,usize,usize> add) on cpu requires nonzero(add);
struct ComponentChoice { u32 key; array<usize,2> registers; };
struct SelectedComponents { array<usize,2> registers; };
struct ComponentEmitter {
    address context;
    cfn<ComponentChoice,address,usize> choice;
    cfn<usize,address,usize,u32> equal;
    cfn<usize,address,usize,usize,usize> select;
};
SelectedComponents impl_select_indexed_components(usize index, usize count, u32 paired, ComponentEmitter emitter) on cpu
    requires nonzero(emitter.choice) requires nonzero(emitter.equal) requires nonzero(emitter.select);
struct IndexedReference { array<usize,2> registers; usize zero; };
struct IndexedReferenceEmitter {
    ComponentEmitter components;
    cfn<usize,address,u32> constant_word;
    cfn<usize,address,usize,usize> add;
};
IndexedReference impl_select_indexed_reference(usize index, u32 byte, usize count,
    IndexedReferenceEmitter emitter) on cpu
    requires nonzero(emitter.constant_word) requires nonzero(emitter.add)
    requires nonzero(emitter.components.choice) requires nonzero(emitter.components.equal)
    requires nonzero(emitter.components.select);
u32 impl_indexed_local_byte(usize first_slot, usize storage_start, u32 byte, address layout,
    cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word);
struct PlaceComponents { address indices; usize count; };
void impl_project_component_selection(PlaceComponents components,address context,cfn<void,address,usize> emit) on cpu
    requires nonzero(emit);
enum DatasetAddressOrigin:u32 { Root=0; Offset=1; Layout=2; Write=3; Field=4; BorrowStride=5; };
enum DatasetAddressOp:u32 { Constant32=0; Constant64=1; Cast32=2; Cast64=3; ShiftLeft=4; ShiftRight=5; Or=6; Multiply=7; Add=8; Add32=9; };
struct DatasetAddressIr {
    address context;
    cfn<usize,address,DatasetAddressOrigin,DatasetAddressOp,usize,usize> emit;
};
struct DatasetAddressPair { array<usize,2> registers; u32 valid; };
struct DatasetWriteComponent { u32 word; u32 bytes; };
struct DatasetAddressHost {
    DatasetAddressIr ir;
    cfn<u32,address> cpu_source;
    cfn<DatasetAddressPair,address,usize,u32,usize,usize> acquire;
};
struct DatasetMemoryInput {
    usize handle; usize row; usize relative; usize stride; usize field;
    u32 declared_stride; u32 direct; u32 write; u32 projected; u32 indexed;
};
struct DatasetMemoryAddress { array<usize,2> registers; usize index; u32 stride; u32 valid; };
DatasetAddressPair impl_generate_dataset_root(usize root, u32 direct, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source) requires nonzero(host.acquire);
SelectedComponents impl_generate_dataset_offset(SelectedComponents base, usize index, usize stride,
    usize field, DatasetAddressIr ir) on cpu requires nonzero(ir.emit);
DatasetMemoryAddress impl_generate_dataset_memory(DatasetMemoryInput input, DatasetAddressHost host,
    cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source)
    requires nonzero(host.acquire) requires nonzero(component);
struct DatasetLoadHost {
    DatasetAddressHost address_host;
    cfn<void,address,DatasetMemoryAddress,usize,u32> load;
};
struct DatasetStoreHost {
    DatasetAddressHost address_host;
    cfn<u32,address,usize> field_width;
    cfn<u32,address,u32> mark_word;
    cfn<usize,address> zero;
    cfn<void,address,DatasetMemoryAddress,usize,usize,u32> store;
};
enum DatasetStoreResult:u32 { Complete=0; Duplicate=1; Access=2; };
struct DomainWriteField { u32 word; u32 bytes; };
struct DomainWriteRegion { u32 start; u32 end; u32 present; };
struct DomainWriteHost {
    address context;
    cfn<DomainWriteField,address,usize> field;
    cfn<DomainWriteRegion,address,u32> region;
    cfn<void,address,usize,u32> selected;
};
void impl_project_domain_write(usize fields, u32 root_offset, DomainWriteHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.region) requires nonzero(host.selected);
struct DatasetIoExtent { usize fields; usize words; usize values; };
void impl_generate_application_loads(DatasetMemoryInput input, address words, DatasetIoExtent extent,
    DatasetLoadHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.load);
DatasetStoreResult impl_generate_application_stores(DatasetMemoryInput input, address words,
    DatasetIoExtent extent, DatasetStoreHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.field_width)
    requires nonzero(host.mark_word) requires nonzero(host.zero) requires nonzero(host.store);
enum DatasetDescriptorKind:u32 { Domain=0; Handle=1; Address=2; };
struct DatasetDescriptorAbi {
    array<u32,4> widths; array<u32,4> offsets; u32 size; u32 alignment; u32 count; DatasetDescriptorKind kind;
};
DatasetDescriptorAbi impl_dataset_descriptor_abi(u32 access, u32 invocation, u32 domain_argument) on cpu;
enum DatasetLayoutValueKind:u32 { Existing=0; Constant=1; Field=2; };
struct DatasetLayoutValue { usize reg; u32 bits; DatasetLayoutValueKind kind; };
struct DatasetFieldInput {
    usize stride; usize offset; u32 size; u32 alignment; u32 field; u32 projected; u32 with_stride;
};
struct DatasetFields { DatasetLayoutValue stride; DatasetLayoutValue offset; };
DatasetFields impl_generate_dataset_fields(DatasetFieldInput input, DatasetAddressIr ir) on cpu
    requires nonzero(input.alignment) requires nonzero(ir.emit);
struct DatasetDescriptorInput {
    usize root; usize length; usize stride; usize offset;
    u32 root_wide; u32 stride_wide; u32 needs_root_wide; u32 needs_stride_wide;
};
struct DatasetStorageRoot { usize reg; u32 valid; };
struct DatasetDescriptor { array<usize,4> registers; u32 valid; };
DatasetDescriptor impl_generate_dataset_descriptor(DatasetDescriptorInput input, DatasetAddressIr ir,
    cfn<DatasetStorageRoot,address> storage_root) on cpu requires nonzero(ir.emit) requires nonzero(storage_root);
SelectedComponents impl_generate_dataset_domain(usize root, usize field) on cpu;
SelectedComponents impl_generate_dataset_stride_words(usize stride, DatasetAddressIr ir) on cpu
    requires nonzero(ir.emit);
enum ApplicationIndexStep:u32 {
    Start=0; Cpu=1; Hold=2; Evaluate=3; Release=4; Validate=5; Bounds=6; ElementKind=7;
    Observe=8; Expression=9; Normalize=10; Place=11; End=12;
};
struct ApplicationIndexFacts { u32 present; u32 owns; u32 expression; };
ApplicationIndexStep impl_application_index_step(ApplicationIndexStep previous, ApplicationIndexFacts facts) on cpu;
struct ApplicationElementStride { usize stride; usize offset; u32 declared; u32 parameter; };
ApplicationElementStride impl_application_element_stride(u32 root_size, u32 alignment, u32 parameter,
    usize stride, usize offset) on cpu requires nonzero(alignment);
void impl_application_field_words(u32 field, usize count, address layout, address output,
    cfn<u32,address,usize> ensures memory(read) word) on cpu requires nonzero(word);
