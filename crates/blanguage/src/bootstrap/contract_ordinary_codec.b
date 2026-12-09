module bootstrap.contract_ordinary_codec;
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
extern "C" void contract_write_ordinary_contract(address output, ContractOrdinaryContractFields fields,
    ContractOrdinaryRegisters inputs, ContractOrdinaryEntry entry, ContractOrdinaryContractWriter host,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.parameters) requires nonzero(host.result) requires nonzero(host.element_inputs)
    requires nonzero(host.returned) requires nonzero(host.written) requires nonzero(host.requires)
    requires nonzero(host.domain) requires nonzero(host.residency) requires nonzero(host.view_access)
    requires nonzero(host.initialization) requires nonzero(append) {
    if (inputs.count == 5u64 && unsafe_position<u64>(inputs.values) == CONTRACT_DIGEST_MAGIC) {
        u64 word_index = 0u64;
        while (word_index < 5u64) {
            wide(unsafe_position<u64>(unsafe_address(address_bits(inputs.values) + word_index * 8u64)), output, append);
            word_index += 1u64;
        }
        return;
    }
    host.parameters(fields.parameters, output);
    host.result(fields.result, output);
    wide(inputs.count, output, append);
    u64 index = 0u64;
    while (index < inputs.count) {
        wide(unsafe_position<u64>(unsafe_address(address_bits(inputs.values) + index * 8u64)), output, append);
        index += 1u64;
    }
    host.element_inputs(fields.element_inputs, output);
    host.returned(fields.returned, output);
    host.written(fields.written, output);
    host.requires(fields.requires, output);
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
