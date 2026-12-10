module bootstrap.operator_types;

extern "C" Plan numeric(Operand a,bool a_literal,Operand b,bool b_literal) on cpu { return impl_numeric(a, a_literal, b, b_literal); }
extern "C" Plan binary(address bytes,u64 length,Operand a,bool a_literal,Operand b,bool b_literal,u32 same) on cpu { return impl_binary(bytes, length, a, a_literal, b, b_literal, same); }
extern "C" Plan unary(address bytes,u64 length,Operand value) on cpu { return impl_unary(bytes, length, value); }
extern "C" GeometryBuiltin source_geometry(address bytes,usize length) on cpu { return impl_source_geometry(bytes, length); }
extern "C" GeometryOutcome geometry_value(GeometryBuiltin builtin,address args,usize count,u32 same,
    address context,cfn<void,address,GeometryStep> step) on cpu requires nonzero(step) { return impl_geometry_value(builtin, args, count, same, context, step); }
extern "C" u32 fixed_index_holds_base(u32 value_borrows,u32 application_element) on cpu { return impl_fixed_index_holds_base(value_borrows, application_element); }
extern "C" FixedProjection plan_fixed_index(FixedIndexShape shape, FixedIndexHost host) on cpu
    requires nonzero(host.in_bounds) requires nonzero(host.observe) requires nonzero(host.constant) { return impl_plan_fixed_index(shape, host); }
extern "C" usize fixed_array_address(FixedArrayAddress layout, FixedArrayEmitter emitter) on cpu
    requires nonzero(layout.alignment) requires nonzero(emitter.scale_index) requires nonzero(emitter.add_offset)
    requires nonzero(emitter.component_offset) requires nonzero(emitter.append_word) { return impl_fixed_array_address(layout, emitter); }
extern "C" void local_vector_words(address slots, usize count, usize start, address words,
    address context, cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word) { impl_local_vector_words(slots, count, start, words, context, component_word); }
extern "C" usize join_vector_offset(u32 nested, usize parent, usize relative,
    address context,cfn<usize,address,usize,usize> add) on cpu requires nonzero(add) { return impl_join_vector_offset(nested, parent, relative, context, add); }
extern "C" SelectedComponents select_indexed_components(usize index, usize count, u32 paired, ComponentEmitter emitter) on cpu
    requires nonzero(emitter.choice) requires nonzero(emitter.equal) requires nonzero(emitter.select) { return impl_select_indexed_components(index, count, paired, emitter); }
extern "C" IndexedReference select_indexed_reference(usize index, u32 byte, usize count,
    IndexedReferenceEmitter emitter) on cpu
    requires nonzero(emitter.constant_word) requires nonzero(emitter.add)
    requires nonzero(emitter.components.choice) requires nonzero(emitter.components.equal)
    requires nonzero(emitter.components.select) { return impl_select_indexed_reference(index, byte, count, emitter); }
extern "C" u32 indexed_local_byte(usize first_slot, usize storage_start, u32 byte, address layout,
    cfn<u32,address,usize> ensures memory(read) component_word) on cpu
    requires nonzero(component_word) { return impl_indexed_local_byte(first_slot, storage_start, byte, layout, component_word); }
extern "C" void project_component_selection(PlaceComponents components,address context,cfn<void,address,usize> emit) on cpu
    requires nonzero(emit) { impl_project_component_selection(components, context, emit); }
extern "C" DatasetAddressPair generate_dataset_root(usize root, u32 direct, DatasetAddressHost host) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source) requires nonzero(host.acquire) { return impl_generate_dataset_root(root, direct, host); }
extern "C" SelectedComponents generate_dataset_offset(SelectedComponents base, usize index, usize stride,
    usize field, DatasetAddressIr ir) on cpu requires nonzero(ir.emit) { return impl_generate_dataset_offset(base, index, stride, field, ir); }
extern "C" DatasetMemoryAddress generate_dataset_memory(DatasetMemoryInput input, DatasetAddressHost host,
    cfn<DatasetWriteComponent,address> component) on cpu
    requires nonzero(host.ir.emit) requires nonzero(host.cpu_source)
    requires nonzero(host.acquire) requires nonzero(component) { return impl_generate_dataset_memory(input, host, component); }
extern "C" void project_domain_write(address fields, usize field_count, address regions, usize region_count,
    u32 root_offset, address context, cfn<void,address,usize,u32> selected) on cpu
    requires nonzero(selected) { impl_project_domain_write(fields, field_count, regions, region_count, root_offset, context, selected); }
extern "C" void generate_application_loads(DatasetMemoryInput input, address words, DatasetIoExtent extent,
    DatasetLoadHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.load) { impl_generate_application_loads(input, words, extent, host); }
extern "C" DatasetStoreResult generate_application_stores(DatasetMemoryInput input, address words,
    DatasetIoExtent extent, DatasetStoreHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.field_width)
    requires nonzero(host.zero) requires nonzero(host.store) { return impl_generate_application_stores(input, words, extent, host); }
extern "C" DatasetDescriptorAbi dataset_descriptor_abi(u32 access, u32 invocation, u32 domain_argument) on cpu { return impl_dataset_descriptor_abi(access, invocation, domain_argument); }
extern "C" DatasetFields generate_dataset_fields(DatasetFieldInput input, DatasetAddressIr ir) on cpu
    requires nonzero(input.alignment) requires nonzero(ir.emit) { return impl_generate_dataset_fields(input, ir); }
extern "C" DatasetDescriptor generate_dataset_descriptor(DatasetDescriptorInput input, DatasetAddressIr ir,
    cfn<DatasetStorageRoot,address> storage_root) on cpu requires nonzero(ir.emit) requires nonzero(storage_root) { return impl_generate_dataset_descriptor(input, ir, storage_root); }
extern "C" SelectedComponents generate_dataset_domain(usize root, usize field) on cpu { return impl_generate_dataset_domain(root, field); }
extern "C" SelectedComponents generate_dataset_stride_words(usize stride, DatasetAddressIr ir) on cpu
    requires nonzero(ir.emit) { return impl_generate_dataset_stride_words(stride, ir); }
extern "C" ApplicationIndexStep application_index_step(ApplicationIndexStep previous, ApplicationIndexFacts facts) on cpu { return impl_application_index_step(previous, facts); }
extern "C" ApplicationElementStride application_element_stride(u32 root_size, u32 alignment, u32 parameter,
    usize stride, usize offset) on cpu requires nonzero(alignment) { return impl_application_element_stride(root_size, alignment, parameter, stride, offset); }
extern "C" void application_field_words(u32 field, usize count, address layout, address output,
    cfn<u32,address,usize> ensures memory(read) word) on cpu requires nonzero(word) { impl_application_field_words(field, count, layout, output, word); }
extern "C" MatrixBuiltin source_matrix_intrinsic(address bytes,usize length) on cpu { return impl_source_matrix_intrinsic(bytes, length); }
extern "C" AtomicBuiltin source_atomic_name(address bytes, usize length, bool statement) on cpu { return impl_source_atomic_name(bytes, length, statement); }
extern "C" u32 source_custom_reduce(address bytes, usize length) on cpu { return impl_source_custom_reduce(bytes, length); }
extern "C" bool atomic_order_allowed(AtomicSourceKind kind, u32 order, u32 failure) on cpu { return impl_atomic_order_allowed(kind, order, failure); }
extern "C" SubgroupResult subgroup_result(SubgroupRule rule, u32 flags) on cpu { return impl_subgroup_result(rule, flags); }
extern "C" CollectiveBuiltin source_collective(address bytes, usize length) on cpu { return impl_source_collective(bytes, length); }
extern "C" bool collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu { return impl_collective_accepts(operation, numeric, integer); }
extern "C" ConstructStatus construct_value(Operand target,address args,usize count,address context,
    cfn<usize,address,ConstructStep> step) on cpu requires nonzero(step) { return impl_construct_value(target, args, count, context, step); }
extern "C" BitcastSignature source_bitcast(address bytes,usize length) on cpu { return impl_source_bitcast(bytes, length); }
extern "C" BitcastPlan bitcast_plan(BitcastSignature signature,usize count,Operand input,usize width) on cpu { return impl_bitcast_plan(signature, count, input, width); }
extern "C" ConversionOutcome convert_value(ConversionInput input,address context,
    cfn<usize,address,ConversionAction,usize,u64> action) on cpu requires nonzero(action) { return impl_convert_value(input, context, action); }
extern "C" MathPreparation prepare_math(usize arity,u32 extremum,address args,usize count) on cpu { return impl_prepare_math(arity, extremum, args, count); }
extern "C" MathShape math_shape(MathPath path,address args,usize count) on cpu { return impl_math_shape(path, args, count); }
extern "C" MathOutcome expand_math(MathPath path,u32 operation,address args,usize count,usize width,
    address context,cfn<usize,address,MathStep> action) on cpu requires nonzero(action) { return impl_expand_math(path, operation, args, count, width, context, action); }
extern "C" ValueUnaryOutcome expand_unary_value(ValueUnaryInput input,address context,
    cfn<usize,address,ValueUnaryAction,usize,u64> action) on cpu requires nonzero(action) { return impl_expand_unary_value(input, context, action); }
extern "C" ValueBinaryOutcome expand_binary_value(ValueBinaryInput input,address context,
    cfn<usize,address,ValueBinaryStep> action) on cpu requires nonzero(action) { return impl_expand_binary_value(input, context, action); }
extern "C" u32 lower_source_binary(SourceBinaryInput input,address context,
    cfn<u32,address,SourceBinaryAction,u32> action) on cpu requires nonzero(action) { return impl_lower_source_binary(input, context, action); }
extern "C" void lower_variant_component(u32 source,u32 target,usize index,address context,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(action) { impl_lower_variant_component(source, target, index, context, action); }
extern "C" void lower_variant_word(WordInput input,address context,
    cfn<WordConstants,address> ensures memory(read) known,
    cfn<u32,address,WordStep> action) on cpu requires nonzero(known) requires nonzero(action) { impl_lower_variant_word(input, context, known, action); }
extern "C" void build_variant_value(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) { impl_build_variant_value(input, context, load, action); }
extern "C" void read_variant_payload(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) { impl_read_variant_payload(input, context, load, action); }
extern "C" void test_variant_tag(VariantInput input,address context,
    cfn<VariantWord,address,u32,u32> load,
    cfn<void,address,VariantStep> action) on cpu requires nonzero(load) requires nonzero(action) { impl_test_variant_tag(input, context, load, action); }
extern "C" BuiltinValueCursor builtin_value_start(address bytes,u64 length) on cpu { return impl_builtin_value_start(bytes, length); }
extern "C" BuiltinValueStep builtin_value_step(BuiltinValueCursor cursor,BuiltinValueFacts facts,address bytes,u64 length) on cpu { return impl_builtin_value_step(cursor, facts, bytes, length); }
extern "C" FunctionFromAddressStep function_from_address_step(FunctionFromAddressCursor cursor,FunctionFromAddressFacts facts) on cpu { return impl_function_from_address_step(cursor, facts); }
extern "C" BuiltinCallStep builtin_call_step(BuiltinCallCursor cursor,BuiltinCallFacts facts,address bytes,usize length) on cpu { return impl_builtin_call_step(cursor, facts, bytes, length); }
extern "C" AtomicTargetPlan atomic_target(u32 kind,u32 access,u32 indexed) on cpu { return impl_atomic_target(kind, access, indexed); }
extern "C" bool atomic_scalar_supported(u32 scalar) on cpu { return impl_atomic_scalar_supported(scalar); }
extern "C" AtomicOperationPlan atomic_operation_plan(AtomicBuiltin builtin,usize count) on cpu { return impl_atomic_operation_plan(builtin, count); }
extern "C" SubgroupBuiltin source_subgroup_name(address bytes,usize length) on cpu { return impl_source_subgroup_name(bytes, length); }
extern "C" SubgroupInput subgroup_input(SubgroupBuiltin builtin,usize count,bool gpu) on cpu { return impl_subgroup_input(builtin, count, gpu); }
extern "C" void subgroup_emit(address operands,usize count,address context,
    cfn<void,address,usize,usize,bool> emit) on cpu requires nonzero(emit) { impl_subgroup_emit(operands, count, context, emit); }
extern "C" void matrix_binary_value(Plan plan,address context,
    cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit) { impl_matrix_binary_value(plan, context, action, emit); }
extern "C" MatrixIntrinsicStatus matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixIntrinsicInput input,
    address context,cfn<u64,address,MatrixCommand> action,cfn<void,address,MatrixStep> emit) on cpu
    requires nonzero(action) requires nonzero(emit) { return impl_matrix_intrinsic_value(builtin, count, input, context, action, emit); }
