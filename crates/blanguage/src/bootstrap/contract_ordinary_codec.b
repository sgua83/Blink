module bootstrap.contract_ordinary_codec;
import blink.windows.native_rows;
import codec.builtin_type;
import codec.value_format;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_columns;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;
import bootstrap.clause_storage;
import bootstrap.condition_codec;
import bootstrap.condition_evaluation;
import bootstrap.condition_order;

extern "C" void contract_write_requirement(address input,address target,address guards,address output,
    cfn<address,address> next,cfn<void,address,address> write_input,
    cfn<void,address,address> write_target,cfn<void,address,address,u64> append) on cpu
    requires nonzero(next) requires nonzero(write_input) requires nonzero(write_target) requires nonzero(append) {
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
    write_input(input,output);
    write_target(target,output);
    wide(1u64,output,append);
    write_proof_condition(address_of(condition),output,append);
    clause_release(condition.no);
    clause_release(condition.yes);
}
struct ContractOrdinaryInline { u32 tag; u32 pad; };
struct ContractResidencyWhen { u32 tag; address when; };
struct ContractResidencyYes { u32 tag; address when; address yes; };
struct ContractResidencySelected { u32 tag; address when; address yes; address no; };

extern "C" void contract_write_residency_part(address source,u64 payload_offset,address output,
    cfn<void,address,address> write_selected,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_selected) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let payload = unsafe_address(address_bits(source) + payload_offset);
    word(tag,output,append);
    if (tag == 0) { wide(unsafe_position<u64>(payload),output,append); }
    else if (tag == 2) { write_selected(payload,output); }
}

extern "C" ReadStatus contract_read_residency_part(Bytes input,inout u64 position,address context,address output,
    u64 payload_offset,cfn<ReadStatus,address,address> read_selected) on cpu
    requires nonzero(read_selected) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractResidencyPart; }
    let payload = unsafe_address(address_bits(output) + payload_offset);
    if (raw_tag.value == 0u64) {
        let value = fixed_value(input,position,8);
        if (value.status != ReadStatus::Success) { return value.status; }
        unsafe_position<u64>(payload) = value.value;
    } else if (raw_tag.value == 2u64) {
        let s = read_selected(context,payload);
        if (s != ReadStatus::Success) { return s; }
    }
    unsafe_position<u32>(output) = u32(raw_tag.value);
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
extern "C" void contract_write_residency_origin(address source,address output,
    cfn<void,address,address> write_input,cfn<void,address,address> write_output,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_input) requires nonzero(write_output) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    let payload = unsafe_address(address_bits(source) + size_of<ContractOrdinaryInline>());
    word(tag,output,append);
    if (tag == 2) { write_input(payload,output); }
    else if (tag == 3) { write_output(payload,output); }
}
extern "C" void contract_write_residency(address source,address output,
    cfn<void,address,address> write_origins,
    cfn<void,address,address> write_branch,cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_origins) requires nonzero(write_branch) requires nonzero(append) {
    let tag = unsafe_position<u32>(source);
    word(tag,output,append);
    if (tag == 1) {
        write_origins(unsafe_address(address_bits(source) + size_of<ContractOrdinaryInline>()),output);
    } else if (tag == 2) {
        let sel = unsafe_position<ContractResidencySelected>(source);
        write_proof_condition(sel.when,output,append);
        write_branch(sel.yes,output);
        write_branch(sel.no,output);
    }
}
extern "C" void contract_write_domain_interface(address output,ContractDomainInterfaceFields fields,ContractDomainInterfaceWriter host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements){host.instance(fields.instance,output);host.target(fields.target,output);host.buffers(fields.buffers,output);host.textures(fields.textures,output);host.write_regions(fields.write_regions,output);host.uniforms(fields.uniforms,output);host.length_requirements(fields.length_requirements,output);host.element_requirements(fields.element_requirements,output);host.prefix_guarantees(fields.prefix_guarantees,output);host.outputs(fields.outputs,output);host.elements(fields.elements,output);}
extern "C" ReadStatus contract_read_domain_interface(address context,ContractDomainInterfaceFields fields,ContractDomainInterfaceReader host) on cpu requires nonzero(host.instance) requires nonzero(host.target) requires nonzero(host.buffers) requires nonzero(host.textures) requires nonzero(host.write_regions) requires nonzero(host.uniforms) requires nonzero(host.length_requirements) requires nonzero(host.element_requirements) requires nonzero(host.prefix_guarantees) requires nonzero(host.outputs) requires nonzero(host.elements){ReadStatus s0=host.instance(context,fields.instance);if(s0!=ReadStatus::Success){return s0;}ReadStatus s1=host.target(context,fields.target);if(s1!=ReadStatus::Success){return s1;}ReadStatus s2=host.buffers(context,fields.buffers);if(s2!=ReadStatus::Success){return s2;}ReadStatus s3=host.textures(context,fields.textures);if(s3!=ReadStatus::Success){return s3;}ReadStatus s4=host.write_regions(context,fields.write_regions);if(s4!=ReadStatus::Success){return s4;}ReadStatus s5=host.uniforms(context,fields.uniforms);if(s5!=ReadStatus::Success){return s5;}ReadStatus s6=host.length_requirements(context,fields.length_requirements);if(s6!=ReadStatus::Success){return s6;}ReadStatus s7=host.element_requirements(context,fields.element_requirements);if(s7!=ReadStatus::Success){return s7;}ReadStatus s8=host.prefix_guarantees(context,fields.prefix_guarantees);if(s8!=ReadStatus::Success){return s8;}ReadStatus s9=host.outputs(context,fields.outputs);if(s9!=ReadStatus::Success){return s9;}ReadStatus s10=host.elements(context,fields.elements);if(s10!=ReadStatus::Success){return s10;}return ReadStatus::Success;}
ReadStatus read_ordinary_registers(Bytes input, inout u64 position, address owner, inout u64 out_count,
    cfn<address,address,u64> reserve) on cpu requires nonzero(reserve) {
    let count = fixed_value(input, position, 8);
    if (count.status != ReadStatus::Success) { return count.status; }
    if (count.value > (input.count - position) / 8u64) { return ReadStatus::Truncated; }
    let values = reserve(owner, count.value);
    u64 index = 0u64;
    while (index < count.value) {
        let value = fixed_value(input, position, 8);
        unsafe_position<u64>(unsafe_address(address_bits(values) + index * 8u64)) = value.value;
        index += 1u64;
    }
    out_count = count.value;
    return ReadStatus::Success;
}
ReadStatus read_ordinary_entry(Bytes input, inout u64 position, inout u32 target, inout u8 frame, inout u8 fallible) on cpu {
    let t = fixed_value(input, position, 4);
    if (t.status != ReadStatus::Success) { return t.status; }
    if (t.value > 2u64) { return ReadStatus::Target; }
    let f = read_boolean(input, position);
    if (f.status != ReadStatus::Success) { return f.status; }
    let fl = read_boolean(input, position);
    if (fl.status != ReadStatus::Success) { return fl.status; }
    target = u32(t.value);
    frame = u8(f.value);
    fallible = u8(fl.value);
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
    array<u64, 2> scratch;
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
    let w = address_of(unsafe_position<WireScan>(slot.scan).scratch[0]);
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
    let w = address_of(unsafe_position<WireScan>(slot.scan).scratch[0]);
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
extern "C" void scan_push_u32(address output, u32 value) on cpu {}
extern "C" void scan_push_u64(address output, u64 value) on cpu {}
extern "C" void scan_push_component(address output, BuiltinScalar scalar, u32 word) on cpu {}
extern "C" ReadRow scan_row(address output, RowKind kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let live = address_of(unsafe_position<WireScan>(slot.scan).slots[1]);
    let scratch = address_of(unsafe_position<WireScan>(slot.scan).scratch[0]);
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
    if (kind == RowKind::Parameter) { return ReadRow(scratch, skip, skip); }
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
    if (kind == OptionalKind::Access) { return address_of(unsafe_position<WireScan>(slot.scan).scratch[0]); }
    if (slot.tag == 5 || slot.tag == 7 || slot.tag == 8 || slot.tag == 9) {
        unsafe_position<WireScan>(slot.scan).non_plain = 1;
        return skip;
    }
    if (slot.tag == 6) { return live; }
    return skip;
}
extern "C" address scan_shape(address output, ShapeTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    return kind == ShapeTag::Literal
        ? address_of(unsafe_position<WireScan>(slot.scan).scratch[0])
        : address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
}
extern "C" ExpressionFields scan_expression(address output, ExpressionTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let scratch = address_of(unsafe_position<WireScan>(slot.scan).scratch[0]);
    return ExpressionFields(skip, skip, skip, skip, skip, skip, skip, scratch, scratch, scratch);
}
extern "C" ConditionFields scan_condition(address output, ConditionTag kind) on cpu {
    let slot = unsafe_position<WireSlot>(output);
    let skip = address_of(unsafe_position<WireScan>(slot.scan).slots[0]);
    let scratch = address_of(unsafe_position<WireScan>(slot.scan).scratch[0]);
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
WireScan wire_scan_empty() on cpu {
    return WireScan(array<u64, 2>(0u64), 0, 0, 0, 0, 0, 0, array<WireSlot, 11>(WireSlot(address(), 0, 0)));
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
        c_function(scan_push_u32),
        c_function(scan_push_u64),
        c_function(scan_push_component),
        c_function(scan_row),
        c_function(scan_argument),
        c_function(scan_optional_value),
        c_function(scan_shape),
        c_function(scan_expression),
        c_function(scan_condition),
        c_function(scan_predicate));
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
    address input_values, u64 input_count, u32 target, u8 frame, u8 fallible,
    u64 written_count, u64 written_stride, ContractOrdinaryContractWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.element_inputs) requires nonzero(host.returned)
    requires nonzero(host.domain) requires nonzero(host.residency)
    requires nonzero(host.view_access) requires nonzero(host.initialization)
    requires nonzero(append) {
    if (input_count == 5u64 && unsafe_position<u64>(input_values) == CONTRACT_DIGEST_MAGIC) {
        u64 word_index = 0u64;
        while (word_index < 5u64) {
            wide(unsafe_position<u64>(unsafe_address(address_bits(input_values) + word_index * 8u64)), output, append);
            word_index += 1u64;
        }
        return;
    }
    append(output, parameters_bytes.data, parameters_bytes.count);
    append(output, result_bytes.data, result_bytes.count);
    wide(input_count, output, append);
    u64 index = 0u64;
    while (index < input_count) {
        wide(unsafe_position<u64>(unsafe_address(address_bits(input_values) + index * 8u64)), output, append);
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
    word(target, output, append);
    byte(frame, output, append);
    byte(fallible, output, append);
    host.domain(fields.domain, output);
    host.residency(fields.residency, output);
    host.view_access(fields.view_access, output);
    host.initialization(fields.initialization, output);
}
extern "C" ReadStatus contract_read_ordinary_contract(address context, Bytes input, address position,
    ContractOrdinaryContractFields fields, address inputs_owner, inout u64 input_count,
    inout u32 target, inout u8 frame, inout u8 fallible,
    ContractOrdinaryContractReader host) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(host.reserve_inputs) {
    if (unsafe_position<u64>(position) == 0u64 && contract_has_digest_magic(input)) {
        let values = host.reserve_inputs(inputs_owner, 5u64);
        u64 word_index = 0u64;
        while (word_index < 5u64) {
            let value = fixed_value(input, unsafe_position<u64>(position), 8);
            unsafe_position<u64>(unsafe_address(address_bits(values) + word_index * 8u64)) = value.value;
            word_index += 1u64;
        }
        input_count = 5u64;
        target = 0; frame = u8(0); fallible = u8(0);
        return ReadStatus::Success;
    }
    ReadStatus status = host.parameters(context, fields.parameters);
    if (status != ReadStatus::Success) { return status; }
    status = host.result(context, fields.result);
    if (status != ReadStatus::Success) { return status; }
    status = read_ordinary_registers(input, unsafe_position<u64>(position), inputs_owner, input_count, host.reserve_inputs);
    if (status != ReadStatus::Success) { return status; }
    status = host.element_inputs(context, fields.element_inputs);
    if (status != ReadStatus::Success) { return status; }
    status = host.returned(context, fields.returned);
    if (status != ReadStatus::Success) { return status; }
    status = host.written(context, fields.written);
    if (status != ReadStatus::Success) { return status; }
    status = host.requires(context, fields.requires);
    if (status != ReadStatus::Success) { return status; }
    status = read_ordinary_entry(input, unsafe_position<u64>(position), target, frame, fallible);
    if (status != ReadStatus::Success) { return status; }
    status = host.domain(context, fields.domain);
    if (status != ReadStatus::Success) { return status; }
    status = host.residency(context, fields.residency);
    if (status != ReadStatus::Success) { return status; }
    status = host.view_access(context, fields.view_access);
    if (status != ReadStatus::Success) { return status; }
    return host.initialization(context, fields.initialization);
}
extern "C" ReadStatus contract_read_residency_origin(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_input,cfn<ReadStatus,address,address> read_output) on cpu
    requires nonzero(read_input) requires nonzero(read_output) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 4u64) { return ReadStatus::ContractResidencyOrigin; }
    let selected = u32(raw_tag.value);
    let payload = unsafe_address(address_bits(output) + size_of<ContractOrdinaryInline>());
    ReadStatus status = ReadStatus::Success;
    if (selected == 2) { status = read_input(context,payload); }
    else if (selected == 3) { status = read_output(context,payload); }
    if (status == ReadStatus::Success) { unsafe_position<u32>(output) = selected; }
    return status;
}
extern "C" ReadStatus contract_read_residency(Bytes input,inout u64 position,address context,address output,
    cfn<ReadStatus,address,address> read_origins,cfn<ReadStatus,address,address> read_when,
    cfn<ReadStatus,address,address> read_branch,cfn<void,address> drop_when,cfn<void,address> drop_branch) on cpu
    requires nonzero(read_origins) requires nonzero(read_when) requires nonzero(read_branch)
    requires nonzero(drop_when) requires nonzero(drop_branch) {
    let raw_tag = fixed_value(input,position,4);
    if (raw_tag.status != ReadStatus::Success) { return raw_tag.status; }
    if (raw_tag.value > 2u64) { return ReadStatus::ContractResidency; }
    let selected = u32(raw_tag.value);
    let base = address_bits(output);
    let payload = unsafe_address(base + size_of<ContractOrdinaryInline>());
    if (selected == 1) {
        let s = read_origins(context,payload);
        if (s != ReadStatus::Success) { return s; }
    } else if (selected == 2) {
        let yes = unsafe_address(base + size_of<ContractResidencyWhen>());
        let no = unsafe_address(base + size_of<ContractResidencyYes>());
        let s0 = read_when(context,payload);
        if (s0 != ReadStatus::Success) { return s0; }
        let s1 = read_branch(context,yes);
        if (s1 != ReadStatus::Success) { drop_when(payload); return s1; }
        let s2 = read_branch(context,no);
        if (s2 != ReadStatus::Success) { drop_branch(yes); drop_when(payload); return s2; }
    }
    unsafe_position<u32>(output) = selected;
    return ReadStatus::Success;
}
struct AccessMergeMeta {
    u32 merged;
    u32 pad;
    u64 pad2;
};

OrderedPlace seek_access_merge(address owner,u64 stride,address key,usize cond_offset,
    cfn<i32,address,address> compare) on cpu requires nonzero(compare) {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    u64 current=tree.root;
    u64 parent=0u64;
    i32 order=i32(0);
    address l_no=unsafe_address(address_bits(key)+cond_offset);
    address l_yes=unsafe_address(address_bits(l_no)+size_of<address>());
    ConditionOrderRoots left_roots=ConditionOrderRoots(l_no,l_yes);
    while(current!=0u64){
        address node_addr=ordered_tree_row(tree.records,stride,current);
        address entry=unsafe_address(address_bits(node_addr)+size_of<OrderedNode>());
        address ra=unsafe_address(address_bits(entry)+size_of<AccessMergeMeta>());
        address r_no=unsafe_address(address_bits(ra)+cond_offset);
        address r_yes=unsafe_address(address_bits(r_no)+size_of<address>());
        order=compare_proof_condition(left_roots,ConditionOrderRoots(r_no,r_yes));
        if(order==i32(0)){order=compare(key,ra);}
        if(order==i32(0)){return OrderedPlace(entry,current,i32(0));}
        parent=current;
        let node=unsafe_position<OrderedNode>(node_addr);
        current=order<i32(0)?node.left:node.right;
    }
    return OrderedPlace(address(),parent,order);
}

extern "C" void group_public_access_conditions(usize stride,PublicAccessGroupHost host) on cpu
    requires nonzero(stride) requires nonzero(host.group_size) requires nonzero(host.borrow_size)
    requires nonzero(host.next) requires nonzero(host.compare)
    requires nonzero(host.project) requires nonzero(host.proof)
    requires nonzero(host.merge_borrow)
    requires nonzero(host.initialization.origin) requires nonzero(host.initialization.borrow)
    requires nonzero(host.drop_key) requires nonzero(host.emit) {
    OrderedTree groups=OrderedTree(address(),0u64,0u64,0u64);
    address scratch=alloc_bytes(u64(host.group_size));
    while(host.next(host.context,scratch)!=0){
        PublicAccessFields fields=host.project(scratch);
        if(fields.resources!=address()){host.initialization.borrow(host.normal,fields.resources);}
        host.initialization.borrow(host.normal,fields.borrow);
        if(fields.proof!=address()){
            let cols=proof_record_columns(fields.proof);
            origin_rows_clear(cols.origins);
            condition_slots_clear(cols.conditions);
            proof_range_column_clear(cols.ranges);
            proof_column_clear(cols.nonzero,ProofColumnKind::Nonzero);
            proof_column_clear(cols.domains,ProofColumnKind::Domains);
            host.proof(host.normal,fields.proof);
        }
        if(fields.initialized.count!=0u64){normalize_public_initialization(fields.initialized,host.normal,host.initialization);}
        if(fields.stored!=address()){host.initialization.borrow(host.normal,fields.stored);}
        let place=ordered_tree_seek(address_of(groups),stride,scratch,host.compare);
        if(place.entry!=address()){
            normalize_condition_union(host.normal,
                unsafe_address(address_bits(place.entry)+host.cond_offset),
                unsafe_address(address_bits(scratch)+host.cond_offset));
            host.drop_key(scratch);
        }else{
            let slot=ordered_tree_insert_slot(address_of(groups),stride,place.parent,place.order);
            copy_bytes(slot,scratch,u64(host.group_size));
            normalize_condition_slot(host.normal,unsafe_address(address_bits(slot)+host.cond_offset));
        }
    }
    free_bytes(scratch);
    if(groups.count==0u64){
        fact_tree_clear(address_of(groups));
        return;
    }
    OrderedTree merged=OrderedTree(address(),0u64,0u64,0u64);
    u64 meta_size=size_of<AccessMergeMeta>();
    u64 merge_payload=meta_size+u64(host.group_size)+u64(host.borrow_size);
    usize merge_stride=usize(size_of<OrderedNode>()+merge_payload);
    if(merge_stride==0u64){
        fact_tree_clear(address_of(groups));
        return;
    }
    address merge_scratch=alloc_bytes(merge_payload);
    FactCursor cursor=ordered_tree_cursor(address_of(groups),stride);
    while(true){
        let slot=ordered_tree_step(address_of(groups),stride,address_of(cursor),0);
        if(slot==address()){break;}
        u32 tag=unsafe_position<u32>(slot);
        if(tag!=1&&tag!=2){
            host.emit(host.context,slot);
            continue;
        }
        PublicAccessFields src_fields=host.project(slot);
        unsafe_position<AccessMergeMeta>(merge_scratch)=AccessMergeMeta(0,0,0u64);
        address dst_group=unsafe_address(address_bits(merge_scratch)+meta_size);
        address dst_saved=unsafe_address(address_bits(dst_group)+u64(host.group_size));
        copy_bytes(dst_group,slot,u64(host.group_size));
        copy_bytes(dst_saved,src_fields.borrow,u64(host.borrow_size));
        address dst_borrow=host.project(dst_group).borrow;
        zero_bytes(dst_borrow,u64(host.borrow_size));
        let place=seek_access_merge(address_of(merged),u64(merge_stride),dst_group,host.cond_offset,host.compare);
        if(place.entry!=address()){
            address existing_saved=unsafe_address(address_bits(place.entry)+meta_size+u64(host.group_size));
            host.merge_borrow(existing_saved,dst_saved);
            unsafe_position<AccessMergeMeta>(place.entry).merged=1;
            copy_bytes(dst_borrow,dst_saved,u64(host.borrow_size));
            host.drop_key(dst_group);
            let cond=unsafe_position<EvaluatedCondition>(unsafe_address(address_bits(dst_group)+host.cond_offset));
            clause_release(cond.no);
            clause_release(cond.yes);
        }else{
            let row=ordered_tree_insert_slot(address_of(merged),merge_stride,place.parent,place.order);
            copy_bytes(row,merge_scratch,merge_payload);
        }
    }
    free_bytes(merge_scratch);
    fact_tree_clear(address_of(groups));
    FactCursor out_cursor=ordered_tree_cursor(address_of(merged),merge_stride);
    while(true){
        let row=ordered_tree_step(address_of(merged),merge_stride,address_of(out_cursor),0);
        if(row==address()){break;}
        address row_group=unsafe_address(address_bits(row)+meta_size);
        address row_saved=unsafe_address(address_bits(row_group)+u64(host.group_size));
        if(unsafe_position<AccessMergeMeta>(row).merged!=0){
            host.initialization.borrow(host.normal,row_saved);
        }
        copy_bytes(host.project(row_group).borrow,row_saved,u64(host.borrow_size));
        host.emit(host.context,row_group);
    }
    fact_tree_clear(address_of(merged));
}

extern "C" void contract_write_residency_call(address output,address function,address arguments,
    address bindings,address path,cfn<void,address,address> write_function,
    cfn<void,address,address> write_arguments,cfn<void,address,address> write_bindings,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_function) requires nonzero(write_arguments)
    requires nonzero(write_bindings) requires nonzero(append) {
    write_function(function,output);
    write_arguments(arguments,output);
    write_bindings(bindings,output);
    address no=negate_graph(path);
    array<address,2> cases=array<address,2>(no,unsafe_position<address>(path));
    write_proof_condition(address_of(cases),output,append);
    clause_release(no);
}

extern "C" ReadStatus contract_read_residency_call(Bytes input,inout u64 position,address context,
    address function,address arguments,address bindings,address path,
    cfn<ReadStatus,address,address> read_function,cfn<ReadStatus,address,address> read_arguments,
    cfn<ReadStatus,address,address> read_bindings,inout u32 invalid_reference) on cpu
    requires nonzero(read_function) requires nonzero(read_arguments) requires nonzero(read_bindings) {
    ReadStatus s0=read_function(context,function);
    if(s0!=ReadStatus::Success){return s0;}
    ReadStatus s1=read_arguments(context,arguments);
    if(s1!=ReadStatus::Success){return s1;}
    ReadStatus s2=read_bindings(context,bindings);
    if(s2!=ReadStatus::Success){return s2;}
    array<address,2> cases=array<address,2>(address(),address());
    let cond=read_proof_condition(input,position,address_of(cases));
    if(cond.invalid_reference!=0){
        invalid_reference=1;
        return ReadStatus::RustError;
    }
    if(cond.wire!=ReadStatus::Success){return cond.wire;}
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    address always=clause_facts(address_of(empty));
    address combined=combine_clause_both(always,cases[1]);
    clause_release(always);
    clause_release(cases[0]);
    clause_release(cases[1]);
    address old=unsafe_position<address>(path);
    unsafe_position<address>(path)=combined;
    clause_release(old);
    return ReadStatus::Success;
}
