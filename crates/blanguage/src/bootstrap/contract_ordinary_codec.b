module bootstrap.contract_ordinary_codec;
import codec.builtin_type;
import codec.value_format;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_evaluation;

extern "C" void contract_write_requirement(address key,address guards,address output,
    cfn<address,address> next,cfn<void,address,address> key_write,
    cfn<void,address,address> condition_write,cfn<void,address,address,u64> append) on cpu
    requires nonzero(next) requires nonzero(key_write) requires nonzero(condition_write) requires nonzero(append) {
    OrderedTree empty = OrderedTree(address(),0u64,0u64,0u64);
    EvaluatedCondition condition = EvaluatedCondition(checked_clause_facts(address_of(empty)),clause_impossible());
    address current = next(guards);
    while (current != address()) {
        let guard = unsafe_position<EvaluatedCondition>(current);
        let combined = EvaluatedCondition(combine_clause_both(condition.no,guard.no),
            combine_clause_either(condition.yes,guard.yes));
        clause_release(condition.no);
        clause_release(condition.yes);
        condition = combined;
        current = next(guards);
    }
    key_write(key,output);
    wide(1u64,output,append);
    condition_write(address_of(condition),output);
    clause_release(condition.no);
    clause_release(condition.yes);
}
extern "C" void contract_write_residency_part(address output,u32 tag,u64 field,address selected,
    cfn<void,address,address> write_selected,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append) {
    word(tag,output,append);
    if (tag == 0) { wide(field,output,append); }
    else if (tag == 2 && write_selected != cfn<void,address,address>()) { write_selected(selected,output); }
}

extern "C" ReadStatus contract_read_residency_part(Bytes input,inout u64 position,address context,
    inout u32 tag,inout u64 field,address selected,cfn<ReadStatus,address,address> read_selected) on cpu
    requires nonzero(read_selected) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractResidencyPart; }
    if (raw_tag.value == 0u64) {
        let value = fixed_value(input,position,8);
        if (value.status != ReadStatus::Success) { return value.status; }
        field = value.value;
    } else if (raw_tag.value == 2u64) {
        let s = read_selected(context,selected);
        if (s != ReadStatus::Success) { return s; }
    }
    tag = u32(raw_tag.value);
    return ReadStatus::Success;
}

extern "C" void contract_write_residency_output_kind(address source,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    let value = unsafe_position<ContractResidencyOutputKind>(source);
    word(value.tag,output,append);
    if (value.tag == 1) { wide(value.parameter,output,append); }
}

extern "C" ReadStatus contract_read_residency_output_kind(Bytes input,inout u64 position,address output) on cpu {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 1u64) { return ReadStatus::ContractResidencyOutputKind; }
    u64 parameter = 0u64;
    if (tag.value == 1u64) {
        let raw = fixed_value(input,position,8);
        if (raw.status != ReadStatus::Success) { return raw.status; }
        parameter = raw.value;
    }
    unsafe_position<ContractResidencyOutputKind>(output) = ContractResidencyOutputKind(u32(tag.value),parameter);
    return ReadStatus::Success;
}
extern "C" void contract_write_residency_input(address output,ContractResidencyInputFields fields,ContractResidencyInputWriter host) on cpu requires nonzero(host.parameter) requires nonzero(host.fields){host.parameter(fields.parameter,output);host.fields(fields.fields,output);}
extern "C" ReadStatus contract_read_residency_input(address context,ContractResidencyInputFields fields,ContractResidencyInputReader host) on cpu requires nonzero(host.parameter) requires nonzero(host.fields){ReadStatus s0=host.parameter(context,fields.parameter);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.fields(context,fields.fields);if(s1!=ReadStatus::Success){return s1;}return ReadStatus::Success;}
extern "C" void contract_write_residency_origin(address output,ContractResidencyOriginKind kind,
    ContractResidencyOriginFields fields,ContractResidencyOriginWriter host,cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.input) requires nonzero(host.output) requires nonzero(append) {
    word(u32(kind),output,append);
    if (kind == ContractResidencyOriginKind::Input) { host.input(fields.input,output); }
    else if (kind == ContractResidencyOriginKind::Output) { host.output(fields.output,output); }
}
extern "C" void contract_write_residency(address output,ContractResidencyKind kind,
    ContractResidencyFields fields,ContractResidencyWriter host,cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.origins) requires nonzero(host.when) requires nonzero(host.branch) requires nonzero(append) {
    word(u32(kind),output,append);
    if (kind == ContractResidencyKind::Origins) {
        host.origins(fields.origins,output);
    } else if (kind == ContractResidencyKind::Selected) {
        host.when(fields.when,output);
        host.branch(fields.yes,output);
        host.branch(fields.no,output);
    }
}
extern "C" void contract_write_residency_output(address output,ContractResidencyOutputFields fields,ContractResidencyOutputWriter host) on cpu requires nonzero(host.function) requires nonzero(host.kind) requires nonzero(host.fields) requires nonzero(host.arguments) requires nonzero(host.bindings){host.function(fields.function,output);host.kind(fields.kind,output);host.fields(fields.fields,output);host.arguments(fields.arguments,output);host.bindings(fields.bindings,output);}
extern "C" ReadStatus contract_read_residency_output(address context,ContractResidencyOutputFields fields,ContractResidencyOutputReader host) on cpu requires nonzero(host.function) requires nonzero(host.kind) requires nonzero(host.fields) requires nonzero(host.arguments) requires nonzero(host.bindings){ReadStatus s0=host.function(context,fields.function);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.kind(context,fields.kind);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.fields(context,fields.fields);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.arguments(context,fields.arguments);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.bindings(context,fields.bindings);if(s4!=ReadStatus::Success){return s4;}return ReadStatus::Success;}
extern "C" void contract_write_domain_output(address output,ContractDomainOutputFields fields,ContractDomainOutputWriter host) on cpu requires nonzero(host.binding) requires nonzero(host.domain) requires nonzero(host.words){host.binding(fields.binding,output);host.domain(fields.domain,output);host.words(fields.words,output);}
extern "C" ReadStatus contract_read_domain_output(address context,ContractDomainOutputFields fields,ContractDomainOutputReader host) on cpu requires nonzero(host.binding) requires nonzero(host.domain) requires nonzero(host.words){ReadStatus s0=host.binding(context,fields.binding);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.domain(context,fields.domain);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.words(context,fields.words);if(s2!=ReadStatus::Success){return s2;}return ReadStatus::Success;}
extern "C" void contract_write_domain_interface(address output,ContractDomainInterfaceFields fields,ContractDomainInterfaceWriter host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements){host.instance(fields.instance,output);host.target(fields.target,output);host.buffers(fields.buffers,output);host.textures(fields.textures,output);host.write_regions(fields.write_regions,output);host.uniforms(fields.uniforms,output);host.length_requirements(fields.length_requirements,output);host.element_requirements(fields.element_requirements,output);host.prefix_guarantees(fields.prefix_guarantees,output);host.outputs(fields.outputs,output);host.elements(fields.elements,output);}
extern "C" ReadStatus contract_read_domain_interface(address context,ContractDomainInterfaceFields fields,ContractDomainInterfaceReader host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements){ReadStatus s0=host.instance(context,fields.instance);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.target(context,fields.target);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.buffers(context,fields.buffers);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.textures(context,fields.textures);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.write_regions(context,fields.write_regions);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.uniforms(context,fields.uniforms);if(s5!=ReadStatus::Success){return s5;}ReadStatus s6=host.length_requirements(context,fields.length_requirements);if(s6!=ReadStatus::Success){return s6;}ReadStatus s7=host.element_requirements(context,fields.element_requirements);if(s7!=ReadStatus::Success){return s7;}ReadStatus s8=host.prefix_guarantees(context,fields.prefix_guarantees);if(s8!=ReadStatus::Success){return s8;}ReadStatus s9=host.outputs(context,fields.outputs);if(s9!=ReadStatus::Success){return s9;}ReadStatus s10=host.elements(context,fields.elements);if(s10!=ReadStatus::Success){return s10;}return ReadStatus::Success;}
extern "C" void contract_write_residency_contract(address output,ContractResidencyContractFields fields,ContractResidencyContractWriter host) on cpu requires nonzero(host.required) requires nonzero(host.calls){host.required(fields.required,output);host.calls(fields.calls,output);}
extern "C" ReadStatus contract_read_residency_contract(address context,ContractResidencyContractFields fields,ContractResidencyContractReader host) on cpu requires nonzero(host.required) requires nonzero(host.calls){ReadStatus s0=host.required(context,fields.required);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.calls(context,fields.calls);if(s1!=ReadStatus::Success){return s1;}return ReadStatus::Success;}
extern "C" void contract_write_residency_call(address output,ContractResidencyCallFields fields,ContractResidencyCallWriter host) on cpu requires nonzero(host.function) requires nonzero(host.arguments) requires nonzero(host.bindings) requires nonzero(host.path){host.function(fields.function,output);host.arguments(fields.arguments,output);host.bindings(fields.bindings,output);host.path(fields.path,output);}
extern "C" ReadStatus contract_read_residency_call(address context,ContractResidencyCallFields fields,ContractResidencyCallReader host) on cpu requires nonzero(host.function) requires nonzero(host.arguments) requires nonzero(host.bindings) requires nonzero(host.path){ReadStatus s0=host.function(context,fields.function);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.arguments(context,fields.arguments);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.bindings(context,fields.bindings);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.path(context,fields.path);if(s3!=ReadStatus::Success){return s3;}return ReadStatus::Success;}
ReadStatus read_ordinary_registers(Bytes input, inout u64 position, inout ContractOrdinaryRegisterInput registers,
    cfn<address,address,u64> reserve) on cpu requires nonzero(reserve) {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 8u64) { return ReadStatus::Truncated; }
    let values = reserve(registers.owner, count.value);
    u64 index = 0u64;
    while (index < count.value) {
        let value = fixed_value(input, position, 8);
        unsafe_position<u64>(unsafe_address(address_bits(values) + index * 8u64)) = value.value;
        index += 1u64;
    }
    registers.count = count.value;
    return ReadStatus::Success;
}
ReadStatus read_ordinary_entry(Bytes input, inout u64 position, inout ContractOrdinaryEntry entry) on cpu {
    let target = fixed_value(input, position, 4);
    if (target.status != ReadStatus::Success) { return target.status; }
    if (target.value > 2u64) { return ReadStatus::Target; }
    let frame = read_boolean(input, position);
    if (frame.status != ReadStatus::Success) { return frame.status; }
    let fallible = read_boolean(input, position);
    if (fallible.status != ReadStatus::Success) { return fallible.status; }
    entry = ContractOrdinaryEntry(u32(target.value), u8(frame.value), u8(fallible.value));
    return ReadStatus::Success;
}
const u64 CONTRACT_DIGEST_MAGIC = 18446744073709551615u64;
bool contract_has_digest_magic(Bytes input) on cpu {
    if (input.count != 40u64) { return false; }
    u64 i = 0u64;
    while (i < 8u64) {
        if (unsafe_position<u8>(unsafe_address(address_bits(input.data) + i)) != u8(255)) { return false; }
        i += 1u64;
    }
    return true;
}
u8 wire_byte_at(Bytes value, u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(value.data) + index));
}
bool wire_is_address_name(Bytes name) on cpu {
    if (name.count != 7u64) { return false; }
    return wire_byte_at(name, 0u64) == u8(97) && wire_byte_at(name, 1u64) == u8(100)
        && wire_byte_at(name, 2u64) == u8(100) && wire_byte_at(name, 3u64) == u8(114)
        && wire_byte_at(name, 4u64) == u8(101) && wire_byte_at(name, 5u64) == u8(115)
        && wire_byte_at(name, 6u64) == u8(115);
}
bool wire_is_task_name(Bytes name) on cpu {
    if (name.count < 5u64) { return false; }
    return wire_byte_at(name, 0u64) == u8(116) && wire_byte_at(name, 1u64) == u8(97)
        && wire_byte_at(name, 2u64) == u8(115) && wire_byte_at(name, 3u64) == u8(107)
        && wire_byte_at(name, 4u64) == u8(60);
}
bool wire_is_internal_name(Bytes name) on cpu {
    if (name.count < 8u64) { return false; }
    return wire_byte_at(name, 0u64) == u8(95) && wire_byte_at(name, 1u64) == u8(95)
        && wire_byte_at(name, 2u64) == u8(98) && wire_byte_at(name, 3u64) == u8(108)
        && wire_byte_at(name, 4u64) == u8(105) && wire_byte_at(name, 5u64) == u8(110)
        && wire_byte_at(name, 6u64) == u8(107) && wire_byte_at(name, 7u64) == u8(95);
}
bool wire_is_frame_name(Bytes name) on cpu {
    if (name.count != 13u64 || !wire_is_internal_name(name)) { return false; }
    return wire_byte_at(name, 8u64) == u8(102) && wire_byte_at(name, 9u64) == u8(114)
        && wire_byte_at(name, 10u64) == u8(97) && wire_byte_at(name, 11u64) == u8(109)
        && wire_byte_at(name, 12u64) == u8(101);
}
struct WireSlot { address scan; u32 tag; u32 pad; };
struct WireScan {
    u64 scratch;
    u32 non_plain;
    u32 is_frame;
    u32 seen_root;
    u32 pending_task;
    u32 pred_non_mem;
    u32 pad;
    array<WireSlot, 11> slots;
};
extern "C" TypeFields scan_type_fields(address output) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let s = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let w = address_of(unsafe_position<WireScan>(slot.scan).scratch);
    if (slot.tag != 1) { return TypeFields(s, s, s, w, w, s, s, s, s, w, w, s, s, s, s); }
    return TypeFields(
        address_of(unsafe_position<WireScan>(slot.scan).slots[2]),
        address_of(unsafe_position<WireScan>(slot.scan).slots[3]),
        s, w, w, s,
        address_of(unsafe_position<WireScan>(slot.scan).slots[4]),
        address_of(unsafe_position<WireScan>(slot.scan).slots[5]),
        address_of(unsafe_position<WireScan>(slot.scan).slots[6]),
        w, w,
        address_of(unsafe_position<WireScan>(slot.scan).slots[4]),
        address_of(unsafe_position<WireScan>(slot.scan).slots[7]),
        address_of(unsafe_position<WireScan>(slot.scan).slots[8]),
        address_of(unsafe_position<WireScan>(slot.scan).slots[9]));
}
extern "C" NameFields scan_name_fields(address output) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let s = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let w = address_of(unsafe_position<WireScan>(slot.scan).scratch);
    return NameFields(s, w, s, w, w, w, s, s);
}
extern "C" FunctionFields scan_function_fields(address output) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let s = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    return FunctionFields(s, s, s);
}
extern "C" ConstantFields scan_constant_fields(address output) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let s = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    return ConstantFields(s, s);
}
extern "C" ReadStatus scan_text(address context, address output, Bytes value) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    if (slot.tag == 2) {
        if (unsafe_position<WireScan>(context).seen_root == 0) {
            unsafe_position<WireScan>(context).seen_root = 1;
            if (wire_is_frame_name(value)) {
                unsafe_position<WireScan>(context).is_frame = 1;
            }
        }
        if (wire_is_address_name(value) || wire_is_internal_name(value)) {
            unsafe_position<WireScan>(context).non_plain = 1;
        }
        unsafe_position<WireScan>(context).pending_task = wire_is_task_name(value) ? 1 : 0;
    }
    return ReadStatus::Success;
}
extern "C" ReadStatus scan_string_option(address context, address output, Bytes value) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    if (slot.tag == 8) { unsafe_position<WireScan>(context).non_plain = 1; }
    return ReadStatus::Success;
}
extern "C" void scan_push_u32(address output, u32 value) on cpu {}
extern "C" void scan_push_u64(address output, u64 value) on cpu {}
extern "C" void scan_push_component(address output, BuiltinScalar scalar, u32 word) on cpu {}
extern "C" ReadRow scan_row(address output, RowKind kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let live = address_of(unsafe_position<WireScan>(slot.scan).slots[1]);
    let scratch = address_of(unsafe_position<WireScan>(slot.scan).scratch);
    if (slot.tag == 3) {
        if (unsafe_position<WireScan>(slot.scan).pending_task != 0) {
            unsafe_position<WireScan>(slot.scan).non_plain = 1;
            unsafe_position<WireScan>(slot.scan).pending_task = 0;
        }
        return ReadRow(skip, skip, skip);
    }
    if (kind == RowKind::Field || kind == RowKind::Variant) {
        if (slot.tag == 4) {
            unsafe_position<WireScan>(slot.scan).pending_task = 0;
            return ReadRow(skip, scratch, live);
        }
        return ReadRow(skip, scratch, skip);
    }
    return ReadRow(skip, skip, skip);
}
extern "C" address scan_argument(address output, ArgumentTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    return address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
}
extern "C" address scan_optional_value(address output, OptionalKind kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let live = address_of(unsafe_position<WireScan>(slot.scan).slots[1]);
    if (slot.tag == 5 || slot.tag == 7 || slot.tag == 9) {
        unsafe_position<WireScan>(slot.scan).non_plain = 1;
        return skip;
    }
    if (slot.tag == 6) { return live; }
    return skip;
}
extern "C" address scan_shape_expression(address output) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    return address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
}
extern "C" void scan_shape_literal(address output, u32 value) on cpu {}
extern "C" ReadStatus scan_shape_name(address context, address output, Bytes value) on cpu {
    return ReadStatus::Success;
}
extern "C" ExpressionFields scan_expression(address output, ExpressionTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let scratch = address_of(unsafe_position<WireScan>(slot.scan).scratch);
    return ExpressionFields(skip, skip, skip, skip, skip, skip, skip, skip, scratch);
}
extern "C" ConditionFields scan_condition(address output, ConditionTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let scratch = address_of(unsafe_position<WireScan>(slot.scan).scratch);
    return ConditionFields(skip, skip, skip, scratch, skip);
}
extern "C" PredicateFields scan_predicate(address output, PredicateTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    if (slot.tag == 10 && kind != PredicateTag::Memory) {
        unsafe_position<WireScan>(slot.scan).pred_non_mem = 1;
    }
    return PredicateFields(skip, skip, skip, skip, skip, skip);
}
extern "C" void scan_access(address output, AccessTag value) on cpu {}
extern "C" void scan_target(address output, TargetTag value) on cpu {}
extern "C" void scan_optional_access(address output, AccessTag value) on cpu {}
extern "C" void scan_expression_span(address output, u64 start, u64 end) on cpu {}
WireScan wire_scan_empty() on cpu {
    return WireScan(0u64, 0, 0, 0, 0, 0, 0, array<WireSlot, 11>(WireSlot(address(), 0, 0)));
}
void wire_scan_bind(address base) on cpu {
    for (tag in 0..11) {
        unsafe_position<WireScan>(base).slots[tag] = WireSlot(base, tag, 0);
    }
}
ReadHost wire_scan_host(address scan_ptr) on cpu {
    return ReadHost(
        scan_ptr,
        unsafe_function<cfn<TypeFields,address> ensures memory(read)>(function_address(c_function(scan_type_fields))),
        unsafe_function<cfn<NameFields,address> ensures memory(read)>(function_address(c_function(scan_name_fields))),
        unsafe_function<cfn<FunctionFields,address> ensures memory(read)>(function_address(c_function(scan_function_fields))),
        unsafe_function<cfn<ConstantFields,address> ensures memory(read)>(function_address(c_function(scan_constant_fields))),
        c_function(scan_text),
        c_function(scan_string_option),
        c_function(scan_push_u32),
        c_function(scan_push_u64),
        c_function(scan_push_component),
        c_function(scan_row),
        c_function(scan_argument),
        c_function(scan_optional_value),
        c_function(scan_shape_expression),
        c_function(scan_shape_literal),
        c_function(scan_shape_name),
        c_function(scan_expression),
        c_function(scan_condition),
        c_function(scan_predicate),
        c_function(scan_access),
        c_function(scan_target),
        c_function(scan_optional_access),
        c_function(scan_expression_span));
}
u32 wire_scan_ty(Bytes input, inout u64 position) on cpu {
    WireScan scan = wire_scan_empty();
    address base = address_of(scan);
    wire_scan_bind(base);
    ReadHost host = wire_scan_host(base);
    if (read_type(input, position, address_of(scan.slots[1]), host) != ReadStatus::Success) { return 0; }
    if (scan.is_frame != 0) { return 3; }
    return scan.non_plain != 0 ? 1 : 2;
}
bool wire_requires_has_ensures(Bytes input) on cpu {
    u64 position = 0u64;
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return true; }
    if (count.value == 0u64) { return false; }
    WireScan scan = wire_scan_empty();
    address base = address_of(scan);
    wire_scan_bind(base);
    ReadHost host = wire_scan_host(base);
    address root_pred = address_of(scan.slots[10]);
    u64 i = 0u64;
    while (i < count.value) {
        let kind = fixed_value(input, position, 4);
        if (kind.status != ReadStatus::Success) { return true; }
        scan.pred_non_mem = 0;
        if (read_predicate(input, position, root_pred, host) != ReadStatus::Success) { return true; }
        if (kind.value == 1u64 && scan.pred_non_mem != 0) { return true; }
        i += 1u64;
    }
    return false;
}
bool wire_result_is_plain(Bytes input) on cpu {
    u64 position = 0u64;
    let present = fixed_value(input, position, 1);
    if (present.status != ReadStatus::Success || present.value == 0u64) { return false; }
    return wire_scan_ty(input, position) == 2;
}
u32 wire_parse_call_parameter(Bytes input, inout u64 position) on cpu {
    let kind = fixed_value(input, position, 4);
    if (kind.status != ReadStatus::Success) { return 0; }
    u32 state = wire_scan_ty(input, position);
    if (state == 0) { return 0; }
    if (kind.value == 0u64) { return state; }
    if (kind.value == 1u64) {
        let access = fixed_value(input, position, 4);
        if (access.status != ReadStatus::Success) { return 0; }
        return state;
    }
    return 0;
}
bool wire_align_parameters(Bytes parameters_bytes, inout u64 param_pos, u64 written_count) on cpu {
    let param_count = fixed_value(parameters_bytes, param_pos, 8);
    if (param_count.status != ReadStatus::Success) { return false; }
    if (param_count.value == written_count) { return true; }
    if (param_count.value == written_count + 1u64) {
        return wire_parse_call_parameter(parameters_bytes, param_pos) == 3;
    }
    return false;
}
extern "C" void contract_write_ordinary_contract(address output, ContractOrdinaryContractFields fields,
    Bytes parameters_bytes, Bytes result_bytes, Bytes requires_bytes,
    ContractOrdinaryRegisters inputs, ContractOrdinaryEntry entry,
    u64 written_count, u64 written_stride, ContractOrdinaryContractWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.element_inputs) requires nonzero(host.returned)
    requires nonzero(host.domain) requires nonzero(host.residency)
    requires nonzero(host.view_access) requires nonzero(host.initialization)
    requires nonzero(append) {
    if (inputs.count == 5u64 && unsafe_position<u64>(inputs.values) == CONTRACT_DIGEST_MAGIC) {
        u64 word_index = 0u64;
        while (word_index < 5u64) {
            wide(unsafe_position<u64>(unsafe_address(address_bits(inputs.values) + word_index * 8u64)), output, append);
            word_index += 1u64;
        }
        return;
    }
    append(output, parameters_bytes.data, parameters_bytes.count);
    append(output, result_bytes.data, result_bytes.count);
    wide(inputs.count, output, append);
    u64 index = 0u64;
    while (index < inputs.count) {
        wide(unsafe_position<u64>(unsafe_address(address_bits(inputs.values) + index * 8u64)), output, append);
        index += 1u64;
    }
    host.element_inputs(fields.element_inputs, output);
    bool has_ensures = wire_requires_has_ensures(requires_bytes);
    if (!has_ensures && wire_result_is_plain(result_bytes)) {
        byte(u8(0), output, append);
    } else {
        host.returned(fields.returned, output);
    }
    wide(written_count, output, append);
    u64 param_pos = 0u64;
    bool aligned = !has_ensures && written_count != 0u64
        && wire_align_parameters(parameters_bytes, param_pos, written_count);
    index = 0u64;
    while (index < written_count) {
        u32 param_state = aligned ? wire_parse_call_parameter(parameters_bytes, param_pos) : 1;
        if (param_state == 0) {
            aligned = false;
            param_state = 1;
        }
        if (param_state == 2) {
            byte(u8(0), output, append);
        } else {
            host.returned(unsafe_address(address_bits(fields.written) + index * written_stride), output);
        }
        index += 1u64;
    }
    append(output, requires_bytes.data, requires_bytes.count);
    word(entry.target, output, append);
    byte(entry.frame, output, append);
    byte(entry.fallible, output, append);
    host.domain(fields.domain, output);
    host.residency(fields.residency, output);
    host.view_access(fields.view_access, output);
    host.initialization(fields.initialization, output);
}
extern "C" ReadStatus contract_read_ordinary_contract(address context, Bytes input, address position,
    ContractOrdinaryContractFields fields, inout ContractOrdinaryRegisterInput inputs, inout ContractOrdinaryEntry entry,
    ContractOrdinaryContractReader host) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(host.reserve_inputs) {
    if (unsafe_position<u64>(position) == 0u64 && contract_has_digest_magic(input)) {
        let values = host.reserve_inputs(inputs.owner, 5u64);
        u64 word_index = 0u64;
        while (word_index < 5u64) {
            let value = fixed_value(input, unsafe_position<u64>(position), 8);
            unsafe_position<u64>(unsafe_address(address_bits(values) + word_index * 8u64)) = value.value;
            word_index += 1u64;
        }
        inputs.count = 5u64;
        entry = ContractOrdinaryEntry(0, u8(0), u8(0));
        return ReadStatus::Success;
    }
    ReadStatus status = host.parameters(context, fields.parameters);
    if (status != ReadStatus::Success) { return status; }
    status = host.result(context, fields.result);
    if (status != ReadStatus::Success) { return status; }
    status = read_ordinary_registers(input, unsafe_position<u64>(position), inputs, host.reserve_inputs);
    if (status != ReadStatus::Success) { return status; }
    status = host.element_inputs(context, fields.element_inputs);
    if (status != ReadStatus::Success) { return status; }
    status = host.returned(context, fields.returned);
    if (status != ReadStatus::Success) { return status; }
    status = host.written(context, fields.written);
    if (status != ReadStatus::Success) { return status; }
    status = host.requires(context, fields.requires);
    if (status != ReadStatus::Success) { return status; }
    status = read_ordinary_entry(input, unsafe_position<u64>(position), entry);
    if (status != ReadStatus::Success) { return status; }
    status = host.domain(context, fields.domain);
    if (status != ReadStatus::Success) { return status; }
    status = host.residency(context, fields.residency);
    if (status != ReadStatus::Success) { return status; }
    status = host.view_access(context, fields.view_access);
    if (status != ReadStatus::Success) { return status; }
    return host.initialization(context, fields.initialization);
}
extern "C" ReadStatus contract_read_residency_origin(Bytes input,inout u64 position,address context,
    ContractResidencyOriginFields fields,ContractResidencyOriginReader host,inout ContractResidencyOriginKind kind) on cpu
    requires nonzero(host.input) requires nonzero(host.output) {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 4u64) { return ReadStatus::ContractResidencyOrigin; }
    let selected = ContractResidencyOriginKind(u32(tag.value));
    ReadStatus status = ReadStatus::Success;
    if (selected == ContractResidencyOriginKind::Input) { status = host.input(context,fields.input); }
    else if (selected == ContractResidencyOriginKind::Output) { status = host.output(context,fields.output); }
    if (status == ReadStatus::Success) { kind = selected; }
    return status;
}
extern "C" ReadStatus contract_read_residency(Bytes input,inout u64 position,address context,
    ContractResidencyFields fields,ContractResidencyReader host,inout ContractResidencyKind kind) on cpu
    requires nonzero(host.origins) requires nonzero(host.when) requires nonzero(host.branch) {
    let tag = fixed_value(input,position,4);
    if (tag.status != ReadStatus::Success) { return tag.status; }
    if (tag.value > 2u64) { return ReadStatus::ContractResidency; }
    let selected = ContractResidencyKind(u32(tag.value));
    ReadStatus status = ReadStatus::Success;
    if (selected == ContractResidencyKind::Origins) {
        status = host.origins(context,fields.origins);
    } else if (selected == ContractResidencyKind::Selected) {
        status = host.when(context,fields.when);
        if (status != ReadStatus::Success) { return status; }
        status = host.branch(context,fields.yes);
        if (status != ReadStatus::Success) { return status; }
        status = host.branch(context,fields.no);
    }
    if (status == ReadStatus::Success) { kind = selected; }
    return status;
}
extern "C" void group_public_access_conditions(usize stride,PublicAccessGroupHost host) on cpu
    requires nonzero(stride) requires nonzero(host.next) requires nonzero(host.compare)
    requires nonzero(host.project) requires nonzero(host.proof)
    requires nonzero(host.initialization.project) requires nonzero(host.initialization.origin)
    requires nonzero(host.initialization.borrow) requires nonzero(host.initialization.condition)
    requires nonzero(host.seed) requires nonzero(host.merge) requires nonzero(host.emit) {
    OrderedTree groups=OrderedTree(address(),0u64,0u64,0u64);
    while(true){
        let access=host.next(host.context);
        if(access==address()){break;}
        PublicAccessFields fields=host.project(access);
        if(fields.resources!=address()){host.initialization.borrow(host.normal,fields.resources);}
        host.initialization.borrow(host.normal,fields.borrow);
        if(fields.proof!=address()){host.proof(host.normal,fields.proof);}
        if(fields.initialized.count!=0u64){normalize_public_initialization(fields.initialized,host.normal,host.initialization);}
        if(fields.stored!=address()){host.initialization.borrow(host.normal,fields.stored);}
        let place=ordered_tree_seek(address_of(groups),stride,access,host.compare);
        if(place.entry!=address()){
            host.merge(host.context,host.normal,place.entry);
        }else{
            let slot=ordered_tree_insert_slot(address_of(groups),stride,place.parent,place.order);
            host.seed(host.context,host.normal,slot);
        }
    }
    FactCursor cursor=ordered_tree_cursor(address_of(groups),stride);
    while(true){
        let slot=ordered_tree_step(address_of(groups),stride,address_of(cursor),0);
        if(slot==address()){break;}
        host.emit(host.context,slot);
    }
    fact_tree_clear(address_of(groups));
}
