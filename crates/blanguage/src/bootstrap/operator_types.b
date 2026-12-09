module bootstrap.operator_types;

extern "C" Plan numeric(Operand a,bool a_literal,Operand b,bool b_literal) on cpu { return impl_numeric(a, a_literal, b, b_literal); }
extern "C" Plan binary(address bytes,u64 length,Operand a,bool a_literal,Operand b,bool b_literal,Queries queries) on cpu
    requires nonzero(queries.same)
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric)
    requires nonzero(queries.views) { return impl_binary(bytes, length, a, a_literal, b, b_literal, queries); }
extern "C" Plan unary(address bytes,u64 length,Operand value,Queries queries) on cpu
    requires nonzero(queries.builtin)
    requires nonzero(queries.numeric) { return impl_unary(bytes, length, value, queries); }
extern "C" MathShape floating_math(usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width) { return impl_floating_math(count, queries); }
extern "C" GeometryBuiltin source_geometry(address bytes,usize length) on cpu { return impl_source_geometry(bytes, length); }
extern "C" GeometryPlan geometry_plan(GeometryBuiltin builtin,usize count,GeometryQueries queries) on cpu
    requires nonzero(queries.values.numeric) requires nonzero(queries.values.scalar)
    requires nonzero(queries.values.width) requires nonzero(queries.same) requires nonzero(queries.float3) { return impl_geometry_plan(builtin, count, queries); }
extern "C" void expand_geometry(GeometryBuiltin builtin,usize width,GeometryEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output)
    requires nonzero(emitter.copy_value) requires nonzero(emitter.move_value)
    requires nonzero(emitter.project_component) requires nonzero(emitter.release_value) { impl_expand_geometry(builtin, width, emitter); }
extern "C" GeometryOutcome geometry_value(GeometryBuiltin builtin,usize count,GeometryHost host) on cpu
    requires nonzero(host.queries.values.numeric) requires nonzero(host.queries.values.scalar)
    requires nonzero(host.queries.values.width) requires nonzero(host.queries.same) requires nonzero(host.queries.float3)
    requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output)
    requires nonzero(host.emitter.copy_value) requires nonzero(host.emitter.move_value)
    requires nonzero(host.emitter.project_component) requires nonzero(host.emitter.release_value)
    requires nonzero(host.uniform) requires nonzero(host.inputs) requires nonzero(host.cross) { return impl_geometry_value(builtin, count, host); }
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
extern "C" void project_domain_write(usize fields, u32 root_offset, DomainWriteHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.region) requires nonzero(host.selected) { impl_project_domain_write(fields, root_offset, host); }
extern "C" void generate_application_loads(DatasetMemoryInput input, address words, DatasetIoExtent extent,
    DatasetLoadHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.load) { impl_generate_application_loads(input, words, extent, host); }
extern "C" DatasetStoreResult generate_application_stores(DatasetMemoryInput input, address words,
    DatasetIoExtent extent, DatasetStoreHost host) on cpu
    requires nonzero(host.address_host.ir.emit) requires nonzero(host.address_host.cpu_source)
    requires nonzero(host.address_host.acquire) requires nonzero(host.field_width)
    requires nonzero(host.mark_word) requires nonzero(host.zero) requires nonzero(host.store) { return impl_generate_application_stores(input, words, extent, host); }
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
extern "C" void expand_square_matrix(u32 width, bool inverse, MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output) requires nonzero(emitter.constant) { impl_expand_square_matrix(width, inverse, emitter); }
extern "C" void expand_matrix_binary(Plan plan,u32 left_count,u32 input_count,MatrixEmitter emitter) on cpu
    requires nonzero(emitter.emit) requires nonzero(emitter.output) { impl_expand_matrix_binary(plan, left_count, input_count, emitter); }
extern "C" MatrixBuiltin source_matrix_intrinsic(address bytes,usize length) on cpu { return impl_source_matrix_intrinsic(bytes, length); }
extern "C" MatrixIntrinsicPlan matrix_intrinsic(MatrixBuiltin builtin,usize count,address context,
    cfn<MatrixIntrinsicInput,address> ensures memory(read) inspect) on cpu requires nonzero(inspect) { return impl_matrix_intrinsic(builtin, count, context, inspect); }
extern "C" void expand_transpose(u32 rows,u32 columns,address context,
    cfn<void,address,u32> output) on cpu requires nonzero(output) { impl_expand_transpose(rows, columns, context, output); }
extern "C" AtomicBuiltin source_atomic(address bytes, usize length, bool statement) on cpu { return impl_source_atomic(bytes, length, statement); }
extern "C" AtomicBuiltin source_atomic_name(address bytes, usize length, bool statement) on cpu { return impl_source_atomic_name(bytes, length, statement); }
extern "C" u32 source_custom_reduce(address bytes, usize length) on cpu { return impl_source_custom_reduce(bytes, length); }
extern "C" bool atomic_order_allowed(AtomicSourceKind kind, u32 order, u32 failure) on cpu { return impl_atomic_order_allowed(kind, order, failure); }
extern "C" SubgroupBuiltin source_subgroup(address bytes, usize length) on cpu { return impl_source_subgroup(bytes, length); }
extern "C" SubgroupResult subgroup_result(SubgroupRule rule, address ty, cfn<u32,address,SubgroupFact> fact) on cpu
    requires nonzero(fact) { return impl_subgroup_result(rule, ty, fact); }
extern "C" CollectiveBuiltin source_collective(address bytes, usize length) on cpu { return impl_source_collective(bytes, length); }
extern "C" bool collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu { return impl_collective_accepts(operation, numeric, integer); }
extern "C" ConstructStatus construct_value(Operand target,usize count,ConstructHost host) on cpu
    requires nonzero(host.queries.fact) requires nonzero(host.queries.same) requires nonzero(host.queries.scalar_identity)
    requires nonzero(host.emitter.argument) requires nonzero(host.emitter.component) requires nonzero(host.emitter.splat)
    requires nonzero(host.uniform) requires nonzero(host.action) { return impl_construct_value(target, count, host); }
extern "C" BitcastSignature source_bitcast(address bytes,usize length) on cpu { return impl_source_bitcast(bytes, length); }
extern "C" BitcastPlan bitcast_plan(BitcastSignature signature,usize count,address context,
    cfn<usize,address> ensures memory(read) width,
    cfn<u32,address,u32,usize> ensures memory(read) builtin) on cpu requires nonzero(width) requires nonzero(builtin) { return impl_bitcast_plan(signature, count, context, width, builtin); }
extern "C" ConversionOutcome convert_value(ConversionInput input,ConversionEmitter emitter) on cpu
    requires nonzero(emitter.source) requires nonzero(emitter.constant) requires nonzero(emitter.action) { return impl_convert_value(input, emitter); }
extern "C" MathPreparation prepare_math(usize arity,u32 extremum,usize count,MathQueries queries) on cpu
    requires nonzero(queries.numeric) requires nonzero(queries.scalar) { return impl_prepare_math(arity, extremum, count, queries); }
extern "C" MathShape math_shape(MathPath path,usize count,MathQueries queries) on cpu
    requires nonzero(queries.scalar) requires nonzero(queries.width) { return impl_math_shape(path, count, queries); }
extern "C" MathOutcome expand_math(MathPath path,u32 operation,usize count,usize width,MathEmitter emitter) on cpu
    requires nonzero(emitter.value) requires nonzero(emitter.action) { return impl_expand_math(path, operation, count, width, emitter); }
extern "C" ValueUnaryOutcome expand_unary_value(ValueUnaryInput input,ValueUnaryEmitter emitter) on cpu
    requires nonzero(emitter.constant) requires nonzero(emitter.action) { return impl_expand_unary_value(input, emitter); }
extern "C" ValueBinaryOutcome expand_binary_value(ValueBinaryInput input,ValueBinaryEmitter emitter) on cpu
    requires nonzero(emitter.divisor)
    requires nonzero(emitter.constant) requires nonzero(emitter.action) { return impl_expand_binary_value(input, emitter); }
extern "C" u32 lower_source_binary(SourceBinaryInput input,SourceBinaryEmitter emitter) on cpu
    requires nonzero(emitter.action) requires nonzero(emitter.reenter) { return impl_lower_source_binary(input, emitter); }
extern "C" void lower_variant_component(u32 source,u32 target,usize index,WordEmitter emitter) on cpu
    requires nonzero(emitter.action) { impl_lower_variant_component(source, target, index, emitter); }
extern "C" void lower_variant_word(WordInput input,WordEmitter emitter) on cpu
    requires nonzero(emitter.component) requires nonzero(emitter.known) requires nonzero(emitter.action) { impl_lower_variant_word(input, emitter); }
extern "C" void build_variant_value(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.active) requires nonzero(emitter.action) { impl_build_variant_value(input, emitter); }
extern "C" void read_variant_payload(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.field) requires nonzero(emitter.load) requires nonzero(emitter.views)
    requires nonzero(emitter.next) requires nonzero(emitter.action) { impl_read_variant_payload(input, emitter); }
extern "C" void test_variant_tag(VariantInput input,VariantEmitter emitter) on cpu
    requires nonzero(emitter.load) requires nonzero(emitter.action) { impl_test_variant_tag(input, emitter); }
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
extern "C" void matrix_binary_value(Plan plan,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output) { impl_matrix_binary_value(plan, host); }
extern "C" MatrixIntrinsicStatus matrix_intrinsic_value(MatrixBuiltin builtin,u64 count,MatrixHost host) on cpu
 requires nonzero(host.action) requires nonzero(host.inspect) requires nonzero(host.transpose)
 requires nonzero(host.emitter.emit) requires nonzero(host.emitter.output) requires nonzero(host.emitter.constant) { return impl_matrix_intrinsic_value(builtin, count, host); }
