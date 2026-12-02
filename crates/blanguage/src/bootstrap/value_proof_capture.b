module bootstrap.value_proof_capture;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.scalar_fold;
import bootstrap.condition_slots;
import bootstrap.clause_storage;
import bootstrap.value_conditions;
import codec.scalar_ranges;

address capture_slot(address data,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(data)+component*stride);
}

address capture_domain(ValueProofSource source,usize component) on cpu {
    return component<source.domain_count ? capture_slot(source.domains,component,size_of<OrderedTree>()) : address();
}

bool capture_nonzero(ValueProofSource source,usize component) on cpu {
    return component<source.nonzero_count && unsafe_position<u8>(capture_slot(source.nonzero,component,1u64))!=u8(0);
}

ProofComponentInput capture_component(ValueProofSource source,usize component,address full) on cpu {
    let storage=component<source.range_count ? capture_slot(source.ranges,component,size_of<ProofRangeStorage>()) : address();
    let records=storage==address() ? full : proof_range_records(storage);
    let count=storage==address() ? 1u64 : unsafe_position<ProofRangeStorage>(storage).count;
    let constant=source.constants==address() ? 0 : 1;
    let bits=constant==0 ? 0u64 : unsafe_position<u64>(capture_slot(source.constants,component,size_of<u64>()));
    return ProofComponentInput(records,count,bits,constant);
}

address component_identity(ValueProofSource source,usize component) on cpu {
    let count=unsafe_position<OrderedTree>(source.origins).count;
    if(component>=count){return address();}
    let row=unsafe_position<OrderedTree>(origin_row(source.origins,component));
    return row.count==0u64 ? address() : row.records;
}

IdentityKey captured_register(ValueProofSource source,usize component) on cpu {
    let at=capture_slot(source.registers,component,size_of<usize>());
    return make_key_identity(NumericIdentity(IdentityKind::Register,unsafe_position<usize>(at),0u64,0u64));
}

address retain_capture_condition(address condition) on cpu {
    if(condition!=address()){clause_retain(condition);}
    return condition;
}

address build_captured_condition(ValueProofSource source,usize component,address scalar,ProofComponentInput input,
    address domain,bool nonzero) on cpu {
    let base=condition_field(source.conditions,component);
    if(inspect_fact_scalar(scalar).kind==2){
        return retain_capture_condition(base);
    }
    ProjectionCases original=ProjectionCases(address(),address());
    if(base!=address()){
        let node=clause_source(address_of(base));
        original=ProjectionCases(unsafe_position<address>(node.left),unsafe_position<address>(node.right));
    }
    let register=captured_register(source,component);
    let borrowed=component_identity(source,component);
    let identity=borrowed==address() ? unsafe_address(address_bits(address_of(register))) : borrowed;
    let cases=value_condition(ValueConditionInput(identity,scalar,input,domain,original,u32(nonzero)));
    return clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes);
}

extern "C" address capture_value_condition(ValueProofSource source,usize component) on cpu {
    let scalar=capture_slot(source.scalar_fields,component,source.scalar_stride);
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let input=capture_component(source,component,fallback);
    return build_captured_condition(source,component,scalar,input,capture_domain(source,component),capture_nonzero(source,component));
}

struct ValueCaptureState {
    address context;
    ValueProofCapture input;
    ValueCaptureOutput output;
    ValueProofCaptureHost host;
};

void append_value_origin(ValueProofCapture input,usize component,bool registered) on cpu {
    OrderedTree row=OrderedTree(address(),0u64,0u64,0u64);
    let output=unsafe_address(address_bits(address_of(row)));
    if(registered){
        if(component_identity(input.source,component)!=address()){
            origin_list_copy(origin_row(input.source.origins,component),output);
        }else{
            let key=captured_register(input.source,component);
            origin_list_insert(output,0u64,unsafe_address(address_bits(address_of(key))));
        }
    }
    origin_rows_push(input.output_origins,output);
}

void copy_capture_domain(address destination,address original) on cpu {
    unsafe_position<OrderedTree>(destination)=OrderedTree(address(),0u64,0u64,0u64);
    if(original!=address()){domain_tree_copy(original,destination);}
}

void copy_capture_domains(ValueProofSource source,address output) on cpu {
    usize component=0u64;
    while(component<source.domain_count){
        copy_capture_domain(capture_slot(output,component,size_of<OrderedTree>()),capture_domain(source,component));
        component+=1u64;
    }
}

void copy_returned_numeric(ValueProofSource source,ValueCaptureOutput output) on cpu {
    usize component=0u64;
    while(component<source.range_count){
        proof_range_clone(capture_slot(source.ranges,component,size_of<ProofRangeStorage>()),
            capture_slot(output.ranges,component,size_of<ProofRangeStorage>()));
        component+=1u64;
    }
    component=0u64;
    while(component<source.nonzero_count){
        unsafe_position<u8>(capture_slot(output.nonzero,component,1u64))=unsafe_position<u8>(capture_slot(source.nonzero,component,1u64));
        component+=1u64;
    }
}

usize selected_component(ValueProofCapture input,usize row) on cpu {
    return unsafe_position<usize>(capture_slot(input.indices,row,size_of<usize>()));
}

bool complete_selection(ValueProofCapture input) on cpu {
    if(input.selected_count!=input.selected_width){return false;}
    usize row=0u64;
    while(row<input.selected_count){
        if(selected_component(input,row)!=row){return false;}
        row+=1u64;
    }
    return true;
}

void capture_row(ValueCaptureState state,usize row,usize component,CaptureStorage storage,
    bool preserve_condition) on cpu requires nonzero(state.host.storage) {
    let source=state.input.source;
    let registered=component<source.registers_count;
    let domain=capture_domain(source,component);
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    address condition=address();
    bool nonzero=false;
    let project_numeric=storage!=CaptureStorage::ConditionsOnly;
    let range=capture_slot(state.output.ranges,row,size_of<ProofRangeStorage>());
    if(project_numeric){unsafe_position<ProofRangeStorage>(range)=ProofRangeStorage(0u64,BitRange(0u64,0u64));}
    if(registered){
        let scalar=capture_slot(source.scalar_fields,component,source.scalar_stride);
        let input=capture_component(source,component,fallback);
        let existing=capture_nonzero(source,component);
        condition=preserve_condition ? retain_capture_condition(condition_field(source.conditions,component))
            : build_captured_condition(source,component,scalar,input,domain,existing);
        if(project_numeric){
            nonzero=proof_component_ranges(u32(fact_scalar_tag(scalar)),input,existing,true,range);
        }
    }else if(project_numeric){
        range_set_full(range);
    }
    if(project_numeric){
        append_value_origin(state.input,component,registered);
        unsafe_position<u8>(capture_slot(state.output.nonzero,row,1u64))=u8(nonzero);
    }
    condition_slots_push(state.input.output_conditions,condition);
    if(storage==CaptureStorage::Project||storage==CaptureStorage::ProjectAddress){
        copy_capture_domain(capture_slot(state.output.domains,row,size_of<OrderedTree>()),domain);
        state.host.storage(state.context,component,storage);
    }
}

void capture_rows(ValueCaptureState state,usize count,bool selected,CaptureStorage storage,
    bool preserve_conditions) on cpu requires nonzero(state.host.storage) {
    usize row=0u64;
    while(row<count){
        let component=selected ? selected_component(state.input,row) : row;
        capture_row(state,row,component,storage,preserve_conditions);
        row+=1u64;
    }
}

extern "C" ValueCaptureLengths capture_value_proof(address context,ValueProofCapture input,
    ValueCaptureKind kind,ValueProofCaptureHost host) on cpu
    requires nonzero(host.prepare) requires nonzero(host.storage) {
    let source=input.source;
    let count=source.registers_count;
    let projected=kind==ValueCaptureKind::Projected;
    let selected=projected||(kind==ValueCaptureKind::Selected&&!complete_selection(input));
    if(selected||kind==ValueCaptureKind::Append){
        let width=selected ? input.selected_count : count;
        let addresses=input.source_addresses!=0||(!selected&&input.output_addresses!=0);
        let align=addresses&&!selected;
        let preparation=align ? CapturePreparation::AlignAddresses : CapturePreparation::Project;
        let storage=addresses ? CaptureStorage::ProjectAddress : CaptureStorage::Project;
        let lengths=ValueCaptureLengths(width,width,width);
        let output=host.prepare(context,preparation,unsafe_position<OrderedTree>(input.output_origins).count,lengths);
        capture_rows(ValueCaptureState(context,input,output,host),width,selected,storage,projected);
        return lengths;
    }
    let returned=kind==ValueCaptureKind::Returned;
    let lengths=returned ? ValueCaptureLengths(source.range_count,source.nonzero_count,source.domain_count)
        : ValueCaptureLengths(count,count,source.domain_count);
    let output=host.prepare(context,CapturePreparation::Preserve,0u64,lengths);
    copy_capture_domains(source,output.domains);
    if(returned){
        origin_rows_copy(source.origins,input.output_origins);
        copy_returned_numeric(source,output);
    }
    capture_rows(ValueCaptureState(context,input,output,host),count,false,
        returned ? CaptureStorage::ConditionsOnly : CaptureStorage::None,false);
    return lengths;
}
