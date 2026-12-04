module bootstrap.value_proof_capture;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_columns;
import bootstrap.proof_ranges;
import bootstrap.proof_range_storage;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.condition_slots;
import bootstrap.clause_storage;
import bootstrap.value_conditions;
import bootstrap.branch_refinement;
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

struct ValueCaptureOutput { address nonzero; address domains; address views; address addresses; };

struct ValueCaptureState {
    address context;
    ValueProofCapture input;
    address ranges;
    ValueCaptureOutput output;
    ValueProofCaptureHost host;
};

void append_value_origin(ValueProofSource source,address output_rows,usize component,bool registered) on cpu {
    OrderedTree row=OrderedTree(address(),0u64,0u64,0u64);
    let output=unsafe_address(address_bits(address_of(row)));
    if(registered){
        if(component_identity(source,component)!=address()){
            origin_list_copy(origin_row(source.origins,component),output);
        }else{
            let key=captured_register(source,component);
            origin_list_insert(output,0u64,unsafe_address(address_bits(address_of(key))));
        }
    }
    origin_rows_push(output_rows,output);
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

void copy_returned_numeric(ValueProofSource source,address ranges,ValueCaptureOutput output) on cpu {
    usize component=0u64;
    while(component<source.range_count){
        proof_range_clone(capture_slot(source.ranges,component,size_of<ProofRangeStorage>()),
            capture_slot(ranges,component,size_of<ProofRangeStorage>()));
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
    let range=capture_slot(state.ranges,row,size_of<ProofRangeStorage>());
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
        append_value_origin(source,state.input.output_origins,component,registered);
        unsafe_position<u8>(capture_slot(state.output.nonzero,row,1u64))=u8(nonzero);
    }
    condition_slots_push(state.input.output_conditions,condition);
    if(storage==CaptureStorage::Project){
        copy_capture_domain(capture_slot(state.output.domains,row,size_of<OrderedTree>()),domain);
        let view=capture_slot(state.output.views,row,state.host.views.stride);
        let address_slot=state.output.addresses==address() ? address()
            : capture_slot(state.output.addresses,row,state.host.addresses.stride);
        state.host.storage(state.context,component,view,address_slot);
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

ValueCaptureOutput capture_output(ValueProofCapture input,usize nonzero,usize domains) on cpu {
    return ValueCaptureOutput(proof_column_tail(input.output_nonzero,nonzero,1u64),
        proof_column_tail(input.output_domains,domains,size_of<OrderedTree>()),address(),address());
}

extern "C" void capture_value_proof(address context,ValueProofCapture input,
    ValueCaptureKind kind,ValueProofCaptureHost host) on cpu
    requires nonzero(host.storage) requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let source=input.source;
    let count=source.registers_count;
    let projected=kind==ValueCaptureKind::Projected;
    let selected=projected||(kind==ValueCaptureKind::Selected&&!complete_selection(input));
    if(selected||kind==ValueCaptureKind::Append){
        let width=selected ? input.selected_count : count;
        let addresses=unsafe_position<ProofColumn>(input.source_addresses).count!=0u64
            ||(!selected&&unsafe_position<ProofColumn>(input.output_addresses).count!=0u64);
        if(addresses&&!selected){
            proof_owned_column_resize(input.output_addresses,unsafe_position<OrderedTree>(input.output_origins).count,host.addresses);
        }
        ValueCaptureOutput output=capture_output(input,width,width);
        output.views=proof_column_tail(input.output_views,width,host.views.stride);
        if(addresses){output.addresses=proof_column_tail(input.output_addresses,width,host.addresses.stride);}
        let ranges=proof_range_column_tail(input.output_ranges,width);
        capture_rows(ValueCaptureState(context,input,ranges,output,host),width,selected,CaptureStorage::Project,projected);
        proof_range_column_commit(input.output_ranges,width);
        proof_column_commit(input.output_nonzero,width);
        proof_column_commit(input.output_domains,width);
        proof_column_commit(input.output_views,width);
        if(addresses){proof_column_commit(input.output_addresses,width);}
        return;
    }
    let returned=kind==ValueCaptureKind::Returned;
    let range_count=returned ? source.range_count : count;
    let nonzero_count=returned ? source.nonzero_count : count;
    proof_owned_column_copy(input.source_views,input.output_views,host.views);
    proof_owned_column_copy(input.source_addresses,input.output_addresses,host.addresses);
    let output=capture_output(input,nonzero_count,source.domain_count);
    let ranges=proof_range_column_tail(input.output_ranges,range_count);
    copy_capture_domains(source,output.domains);
    if(returned){
        origin_rows_copy(source.origins,input.output_origins);
        copy_returned_numeric(source,ranges,output);
    }
    capture_rows(ValueCaptureState(context,input,ranges,output,host),count,false,
        returned ? CaptureStorage::ConditionsOnly : CaptureStorage::None,false);
    proof_range_column_commit(input.output_ranges,range_count);
    proof_column_commit(input.output_nonzero,nonzero_count);
    proof_column_commit(input.output_domains,source.domain_count);
}

struct CastDomainTarget {
    address output;
    bool used;
};

extern "C" address cast_output_domain(address context) on cpu {
    let output=unsafe_position<CastDomainTarget>(context).output;
    unsafe_position<CastDomainTarget>(context)=CastDomainTarget(output,true);
    return output;
}

bool bind_cast_domain(IndexDomainKey key,address path,ProofDomainColumns columns) on cpu {
    let domain=unsafe_address(address_bits(address_of(key)));
    if(!cast_index_domain(domain,path,2u64)){return false;}
    bind_proof_domain_columns(columns,domain);
    return true;
}

void project_cast_domains(address domains,address path,ProofDomainColumns columns) on cpu {
    if(domains==address()){return;}
    FactCursor cursor=domain_tree_cursor(domains);
    address current=domain_tree_next(domains,address_of(cursor),0);
    while(current!=address()){
        bind_cast_domain(unsafe_position<IndexDomainKey>(current),path,columns);
        current=domain_tree_next(domains,address_of(cursor),0);
    }
}

bool relate_cast_origins(ValueProofSource source,usize component,address fallback,u8 tag,address path,
    ProofDomainColumns columns) on cpu {
    let first=component_identity(source,component);
    if(first==address()){
        return bind_cast_domain(common_range_key(fallback,tag),path,columns);
    }
    let row=unsafe_position<OrderedTree>(origin_row(source.origins,component));
    bool retained=false;
    usize origin=0u64;
    while(origin<row.count){
        let key=capture_slot(first,origin,size_of<IdentityKey>());
        retained=bind_cast_domain(common_range_key(key,tag),path,columns)||retained;
        origin+=1u64;
    }
    return retained;
}

bool cast_proof_row(address addresses,ValueCastInput cast_input,u32 target,cfn<void,address,usize> clear_address,
    usize component,address full) on cpu requires nonzero(clear_address) {
    let source=cast_input.source;
    let scalar=capture_slot(source.scalar_fields,component,source.scalar_stride);
    let tag=u32(fact_scalar_tag(scalar));
    let input=capture_component(source,component,full);
    let nonzero=capture_nonzero(source,component);
    let domain=capture_domain(source,component);
    let range_output=proof_range_column_row(cast_input.range_column,component);
    let nonzero_output=capture_slot(unsafe_position<ProofColumn>(cast_input.nonzero).rows,component,1u64);
    let domain_output=capture_slot(unsafe_position<ProofColumn>(cast_input.domains).rows,component,size_of<OrderedTree>());
    if(tag==target){
        unsafe_position<u8>(nonzero_output)=u8(proof_component_ranges(tag,input,nonzero,true,range_output));
        append_value_origin(source,cast_input.origins,component,true);
        condition_slots_push(cast_input.conditions,build_captured_condition(source,component,scalar,input,domain,nonzero));
        if(domain!=address()){domain_tree_copy(domain,domain_output);}
        return false;
    }
    let known_origin=component_identity(source,component);
    let register=captured_register(source,component);
    let fallback=unsafe_address(address_bits(address_of(register)));
    let origin=known_origin==address() ? fallback : known_origin;
    CastDomainTarget destination=CastDomainTarget(domain_output,false);
    let effect=proof_cast_component(tag,target,input.records,input.count,range_output,input.bits,input.constant,
        u32(nonzero),domain,origin,address_of(destination),c_function(cast_output_domain));
    unsafe_position<u8>(nonzero_output)=u8(effect.nonzero!=0);
    if(effect.address_preserved==0){clear_address(addresses,component);}
    let condition=effect.condition_preserved==0 ? address() : build_captured_condition(source,component,scalar,input,domain,nonzero);
    condition_slots_push(cast_input.conditions,condition);
    let path_values=array<u8,2>(u8(tag),u8(target));
    let path=unsafe_address(address_bits(address_of(path_values)));
    let columns=ProofDomainColumns(range_output,nonzero_output,domain_output);
    project_cast_domains(domain,path,columns);
    let related=effect.origin==CastOrigin::Relate
        &&relate_cast_origins(source,component,fallback,u8(tag),path,columns);
    append_value_origin(source,cast_input.origins,component,effect.origin==CastOrigin::Preserve);
    return destination.used||related;
}

extern "C" void cast_value_proof(address addresses,ValueCastInput input,u32 target,
    cfn<void,address,usize> clear_address) on cpu requires nonzero(clear_address) {
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let width=input.source.registers_count;
    proof_range_column_resize(input.range_column,width,false);
    proof_column_resize(input.nonzero,ProofColumnKind::Nonzero,width);
    proof_column_resize(input.domains,ProofColumnKind::Domains,max(width,input.source.domain_count));
    usize domains=input.source.domain_count;
    usize component=0u64;
    while(component<width){
        if(cast_proof_row(addresses,input,target,clear_address,component,fallback)){
            domains=max(domains,component+1u64);
        }
        component+=1u64;
    }
    proof_column_resize(input.domains,ProofColumnKind::Domains,domains);
}

extern "C" void bitcast_value_proof(ValueProofSource source,u32 target,address output) on cpu {
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let ranges=proof_range_column_tail(output,source.registers_count);
    usize component=0u64;
    while(component<source.registers_count){
        let input=capture_component(source,component,fallback);
        let range=capture_slot(ranges,component,size_of<ProofRangeStorage>());
        unsafe_position<ProofRangeStorage>(range)=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        proof_bitcast_component(target,input.records,input.count,u32(capture_nonzero(source,component)),range);
        component+=1u64;
    }
    proof_range_column_commit(output,source.registers_count);
}

address range_endpoint_clause(address scalar,address identity,BitRange interval) on cpu {
    OrderedTree facts=OrderedTree(address(),0u64,0u64,0u64);
    FactKey key;
    let raw=unsafe_address(address_bits(address_of(key)));
    materialize_fact(fact_bound(identity,scalar,interval.lower,1),raw);
    fact_tree_insert(address_of(facts),raw);
    materialize_fact(fact_bound(identity,scalar,interval.upper,0),raw);
    fact_tree_insert(address_of(facts),raw);
    return checked_clause_facts(address_of(facts));
}

address append_component_range(address path,ValueProofSource source,usize component,address scalar,RangeInput ranges) on cpu
    requires nonzero(ranges.get) {
    let register=captured_register(source,component);
    let origin=component_identity(source,component);
    let identity=origin==address() ? unsafe_address(address_bits(address_of(register))) : origin;
    address selected=clause_impossible();
    usize index=0u64;
    while(index<ranges.count){
        let interval=range_endpoint_clause(scalar,identity,ranges.get(ranges.values,index));
        let extended=combine_clause_either(selected,interval);
        clause_release(interval);
        clause_release(selected);
        selected=extended;
        index+=1u64;
    }
    let combined=combine_clause_both(path,selected);
    clause_release(path);
    clause_release(selected);
    return combined;
}

extern "C" address declared_range_path(ValueProofSource source,address scalar,RangeInput ranges) on cpu
    requires nonzero(ranges.get) {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    address path=clause_facts(address_of(empty));
    usize component=0u64;
    while(component<source.registers_count){
        path=append_component_range(path,source,component,scalar,ranges);
        component+=1u64;
    }
    return path;
}

extern "C" address observed_range_path(ValueProofSource source,address scalar) on cpu {
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    address path=clause_facts(address_of(empty));
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let tag=u32(fact_scalar_tag(scalar));
    usize component=0u64;
    while(component<source.registers_count){
        let input=capture_component(source,component,fallback);
        ProofRangeStorage projected=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        let storage=address_of(projected);
        proof_component_ranges(tag,input,capture_nonzero(source,component),false,storage);
        let ranges=RangeInput(proof_range_records(storage),projected.count,c_function(proof_range_record));
        path=append_component_range(path,source,component,scalar,ranges);
        proof_range_drop(storage);
        component+=1u64;
    }
    return path;
}
