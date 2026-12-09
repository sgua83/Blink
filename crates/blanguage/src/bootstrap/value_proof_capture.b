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
import bootstrap.condition_slot_fields;
import bootstrap.clause_storage;
import bootstrap.value_conditions;
import bootstrap.sparse_proof_columns;
import codec.scalar_ranges;

struct CaptureSource { ValueProofSource value; ProofRecordColumns proof; };

CaptureSource capture_source(ValueProofSource value) on cpu {
    return CaptureSource(value,proof_record_columns(value.proof));
}

address capture_slot(address data,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(data)+component*stride);
}

address capture_domain(CaptureSource source,usize component) on cpu {
    let column=unsafe_position<ProofColumn>(source.proof.domains);
    return component<column.count ? capture_slot(column.rows,component,size_of<OrderedTree>()) : address();
}

bool capture_nonzero(CaptureSource source,usize component) on cpu {
    let column=unsafe_position<ProofColumn>(source.proof.nonzero);
    return component<column.count && unsafe_position<u8>(capture_slot(column.rows,component,1u64))!=u8(0);
}

ProofComponentInput capture_component(CaptureSource source,usize component,address full) on cpu {
    let range_count=unsafe_position<ProofRangeColumn>(source.proof.ranges).count;
    let storage=component<range_count ? proof_range_column_row(source.proof.ranges,component) : address();
    let records=storage==address() ? full : proof_range_records(storage);
    let count=storage==address() ? 1u64 : unsafe_position<ProofRangeStorage>(storage).count;
    let constant=source.value.constants==address() ? 0 : 1;
    let bits=constant==0 ? 0u64 : unsafe_position<u64>(capture_slot(source.value.constants,component,size_of<u64>()));
    return ProofComponentInput(records,count,bits,constant);
}

address component_identity(CaptureSource source,usize component) on cpu {
    let count=unsafe_position<OrderedTree>(source.proof.origins).count;
    if(component>=count){return address();}
    let row=unsafe_position<OrderedTree>(origin_row(source.proof.origins,component));
    return row.count==0u64 ? address() : row.records;
}

IdentityKey captured_register(CaptureSource source,usize component) on cpu {
    let at=capture_slot(source.value.registers,component,size_of<usize>());
    return make_key_identity(NumericIdentity(IdentityKind::Register,unsafe_position<usize>(at),0u64,0u64));
}

address retain_capture_condition(address condition) on cpu {
    if(condition!=address()){clause_retain(condition);}
    return condition;
}

ProjectionCases captured_component_cases(CaptureSource source,usize component,address scalar,
    ProofComponentInput input,address domain,bool nonzero,address base) on cpu {
    ProjectionCases original=ProjectionCases(address(),address());
    if(base!=address()){
        let node=clause_source(address_of(base));
        original=ProjectionCases(unsafe_position<address>(node.left),unsafe_position<address>(node.right));
    }
    let register=captured_register(source,component);
    let borrowed=component_identity(source,component);
    let identity=borrowed==address() ? unsafe_address(address_bits(address_of(register))) : borrowed;
    return value_condition(ValueConditionInput(identity,scalar,input,domain,original,u32(nonzero)));
}

address build_captured_condition(CaptureSource source,usize component,address scalar,ProofComponentInput input,
    address domain,bool nonzero) on cpu {
    let base=condition_field(source.proof.conditions,component);
    if(inspect_fact_scalar(scalar).kind==2){return retain_capture_condition(base);}
    let cases=captured_component_cases(source,component,scalar,input,domain,nonzero,base);
    return clause_pair(StoredClauseKind::Condition,0,cases.no,cases.yes);
}

extern "C" ProjectionCases capture_value_cases(ValueProofSource value,usize component) on cpu {
    let source=capture_source(value);
    let scalar=capture_slot(value.scalar_fields,component,value.scalar_stride);
    let full=BitRange(0u64,18446744073709551615u64);
    let input=capture_component(source,component,unsafe_address(address_bits(address_of(full))));
    return captured_component_cases(source,component,scalar,input,capture_domain(source,component),
        capture_nonzero(source,component),condition_field(source.proof.conditions,component));
}

extern "C" address capture_value_condition(ValueProofSource value,usize component) on cpu {
    let source=capture_source(value);
    let scalar=capture_slot(source.value.scalar_fields,component,source.value.scalar_stride);
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let input=capture_component(source,component,fallback);
    return build_captured_condition(source,component,scalar,input,capture_domain(source,component),capture_nonzero(source,component));
}

struct ValueCaptureOutput { address nonzero; address domains; address views; address addresses; };

struct ValueCaptureState {
    CaptureSource source;
    address indices;
    address origins;
    address conditions;
    address ranges;
    ValueCaptureOutput output;
    ProofStorageRows host;
};

void append_value_origin(CaptureSource source,address output_rows,usize component,bool registered) on cpu {
    OrderedTree row=OrderedTree(address(),0u64,0u64,0u64);
    let output=unsafe_address(address_bits(address_of(row)));
    if(registered){
        if(component_identity(source,component)!=address()){
            origin_list_copy(origin_row(source.proof.origins,component),output);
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

usize selected_component(address indices,usize row) on cpu {
    return unsafe_position<usize>(capture_slot(indices,row,size_of<usize>()));
}

bool complete_selection(ValueProofCapture input) on cpu {
    if(input.selected_count!=input.selected_width){return false;}
    usize row=0u64;
    while(row<input.selected_count){
        if(selected_component(input.indices,row)!=row){return false;}
        row+=1u64;
    }
    return true;
}

void capture_row(ValueCaptureState state,usize row,usize component,CaptureStorage storage,
    bool preserve_condition) on cpu
    requires nonzero(state.host.views.stride) requires nonzero(state.host.views.copy) requires nonzero(state.host.views.empty)
    requires nonzero(state.host.addresses.stride) requires nonzero(state.host.addresses.copy)
    requires nonzero(state.host.addresses.empty) {
    let source=state.source;
    let registered=component<source.value.registers_count;
    let domain=capture_domain(source,component);
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    address condition=address();
    bool nonzero=false;
    let project_numeric=storage!=CaptureStorage::ConditionsOnly;
    let range=project_numeric ? capture_slot(state.ranges,row,size_of<ProofRangeStorage>()) : address();
    if(project_numeric){unsafe_position<ProofRangeStorage>(range)=ProofRangeStorage(0u64,BitRange(0u64,0u64));}
    if(registered){
        let scalar=capture_slot(source.value.scalar_fields,component,source.value.scalar_stride);
        let input=capture_component(source,component,fallback);
        let existing=capture_nonzero(source,component);
        condition=preserve_condition ? retain_capture_condition(condition_field(source.proof.conditions,component))
            : build_captured_condition(source,component,scalar,input,domain,existing);
        if(project_numeric){
            nonzero=proof_component_ranges(u32(fact_scalar_tag(scalar)),input,existing,true,range);
        }
    }else if(project_numeric){
        range_set_full(range);
    }
    if(project_numeric){
        append_value_origin(source,state.origins,component,registered);
        unsafe_position<u8>(capture_slot(state.output.nonzero,row,1u64))=u8(nonzero);
    }
    condition_slots_push(state.conditions,condition);
    if(storage==CaptureStorage::Project){
        copy_capture_domain(capture_slot(state.output.domains,row,size_of<OrderedTree>()),domain);
        let view=capture_slot(state.output.views,row,state.host.views.stride);
        proof_owned_column_copy_row(source.proof.views,component,view,state.host.views);
        if(state.output.addresses!=address()){
            let slot=capture_slot(state.output.addresses,row,state.host.addresses.stride);
            proof_owned_column_copy_row(source.proof.addresses,component,slot,state.host.addresses);
        }
    }
}

void capture_rows(ValueCaptureState state,usize count,bool selected,CaptureStorage storage,
    bool preserve_conditions) on cpu
    requires nonzero(state.host.views.stride) requires nonzero(state.host.views.copy) requires nonzero(state.host.views.empty)
    requires nonzero(state.host.addresses.stride) requires nonzero(state.host.addresses.copy)
    requires nonzero(state.host.addresses.empty) {
    usize row=0u64;
    while(row<count){
        let component=selected ? selected_component(state.indices,row) : row;
        capture_row(state,row,component,storage,preserve_conditions);
        row+=1u64;
    }
}

ValueCaptureOutput capture_output(ProofRecordColumns destination,usize nonzero,usize domains) on cpu {
    return ValueCaptureOutput(proof_column_tail(destination.nonzero,nonzero,1u64),
        proof_column_tail(destination.domains,domains,size_of<OrderedTree>()),address(),address());
}

void capture_proof_rows(ValueProofCapture input,
    ValueCaptureKind kind,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy) requires nonzero(host.views.empty)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let source=capture_source(input.source);
    let destination=proof_record_columns(input.output);
    let count=source.value.registers_count;
    let projected=kind==ValueCaptureKind::Projected;
    let selected=projected||(kind==ValueCaptureKind::Selected&&!complete_selection(input));
    if(selected||kind==ValueCaptureKind::Append){
        let width=selected ? input.selected_count : count;
        let addresses=unsafe_position<ProofColumn>(source.proof.addresses).count!=0u64
            ||(!selected&&unsafe_position<ProofColumn>(destination.addresses).count!=0u64);
        if(addresses&&!selected){
            proof_owned_column_resize(destination.addresses,unsafe_position<OrderedTree>(destination.origins).count,host.addresses);
        }
        ValueCaptureOutput output=capture_output(destination,width,width);
        output.views=proof_column_tail(destination.views,width,host.views.stride);
        if(addresses){output.addresses=proof_column_tail(destination.addresses,width,host.addresses.stride);}
        let ranges=proof_range_column_tail(destination.ranges,width);
        capture_rows(ValueCaptureState(source,input.indices,destination.origins,destination.conditions,ranges,output,host),width,selected,CaptureStorage::Project,projected);
        proof_range_column_commit(destination.ranges,width);
        proof_column_commit(destination.nonzero,width);
        proof_column_commit(destination.domains,width);
        proof_column_commit(destination.views,width);
        if(addresses){proof_column_commit(destination.addresses,width);}
        return;
    }
    proof_owned_column_copy(source.proof.views,destination.views,host.views);
    proof_owned_column_copy(source.proof.addresses,destination.addresses,host.addresses);
    proof_column_copy(source.proof.domains,destination.domains,ProofColumnKind::Domains);
    if(kind==ValueCaptureKind::Returned){
        origin_rows_copy(source.proof.origins,destination.origins);
        proof_range_column_copy(source.proof.ranges,destination.ranges);
        proof_column_copy(source.proof.nonzero,destination.nonzero,ProofColumnKind::Nonzero);
        let output=ValueCaptureOutput(address(),address(),address(),address());
        capture_rows(ValueCaptureState(source,input.indices,destination.origins,destination.conditions,address(),output,host),count,false,CaptureStorage::ConditionsOnly,false);
        return;
    }
    let nonzero=proof_column_tail(destination.nonzero,count,1u64);
    let output=ValueCaptureOutput(nonzero,address(),address(),address());
    let ranges=proof_range_column_tail(destination.ranges,count);
    capture_rows(ValueCaptureState(source,input.indices,destination.origins,destination.conditions,ranges,output,host),count,false,CaptureStorage::None,false);
    proof_range_column_commit(destination.ranges,count);
    proof_column_commit(destination.nonzero,count);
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

bool relate_cast_origins(CaptureSource source,usize component,address fallback,u8 tag,address path,
    ProofDomainColumns columns) on cpu {
    let first=component_identity(source,component);
    if(first==address()){
        return bind_cast_domain(common_range_key(fallback,tag),path,columns);
    }
    let row=unsafe_position<OrderedTree>(origin_row(source.proof.origins,component));
    bool retained=false;
    usize origin=0u64;
    while(origin<row.count){
        let key=capture_slot(first,origin,size_of<IdentityKey>());
        retained=bind_cast_domain(common_range_key(key,tag),path,columns)||retained;
        origin+=1u64;
    }
    return retained;
}

bool cast_proof_row(CaptureSource source,ProofRecordColumns output,u32 target,ProofOwnedRows addresses,usize component,address full) on cpu
    requires nonzero(addresses.stride) requires nonzero(addresses.empty) requires nonzero(addresses.drop) {
    let scalar=capture_slot(source.value.scalar_fields,component,source.value.scalar_stride);
    let tag=u32(fact_scalar_tag(scalar));
    let input=capture_component(source,component,full);
    let nonzero=capture_nonzero(source,component);
    let domain=capture_domain(source,component);
    let range_output=proof_range_column_row(output.ranges,component);
    let nonzero_output=capture_slot(unsafe_position<ProofColumn>(output.nonzero).rows,component,1u64);
    let domain_output=capture_slot(unsafe_position<ProofColumn>(output.domains).rows,component,size_of<OrderedTree>());
    if(tag==target){
        unsafe_position<u8>(nonzero_output)=u8(proof_component_ranges(tag,input,nonzero,true,range_output));
        append_value_origin(source,output.origins,component,true);
        condition_slots_push(output.conditions,build_captured_condition(source,component,scalar,input,domain,nonzero));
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
    if(effect.address_preserved==0){proof_owned_column_reset_row(output.addresses,component,addresses);}
    let condition=effect.condition_preserved==0 ? address() : build_captured_condition(source,component,scalar,input,domain,nonzero);
    condition_slots_push(output.conditions,condition);
    let path_values=array<u8,2>(u8(tag),u8(target));
    let path=unsafe_address(address_bits(address_of(path_values)));
    let columns=ProofDomainColumns(range_output,nonzero_output,domain_output);
    project_cast_domains(domain,path,columns);
    let related=effect.origin==CastOrigin::Relate
        &&relate_cast_origins(source,component,fallback,u8(tag),path,columns);
    append_value_origin(source,output.origins,component,effect.origin==CastOrigin::Preserve);
    return destination.used||related;
}

void cast_proof_rows(ValueProofSource value,address proof,u32 target,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    let source=capture_source(value);
    let output=proof_record_columns(proof);
    proof_owned_column_copy(source.proof.views,output.views,host.views);
    proof_owned_column_copy(source.proof.addresses,output.addresses,host.addresses);
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let width=source.value.registers_count;
    proof_range_column_resize(output.ranges,width,false);
    proof_column_resize(output.nonzero,ProofColumnKind::Nonzero,width);
    let source_domains=unsafe_position<ProofColumn>(source.proof.domains).count;
    proof_column_resize(output.domains,ProofColumnKind::Domains,max(width,source_domains));
    usize domains=source_domains;
    usize component=0u64;
    while(component<width){
        if(cast_proof_row(source,output,target,host.addresses,component,fallback)){
            domains=max(domains,component+1u64);
        }
        component+=1u64;
    }
    proof_column_resize(output.domains,ProofColumnKind::Domains,domains);
}

void bitcast_proof_ranges(ValueProofSource value,u32 target,address output) on cpu {
    let source=capture_source(value);
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let ranges=proof_range_column_tail(output,source.value.registers_count);
    usize component=0u64;
    while(component<source.value.registers_count){
        let input=capture_component(source,component,fallback);
        let range=capture_slot(ranges,component,size_of<ProofRangeStorage>());
        unsafe_position<ProofRangeStorage>(range)=ProofRangeStorage(0u64,BitRange(0u64,0u64));
        proof_bitcast_component(target,input.records,input.count,u32(capture_nonzero(source,component)),range);
        component+=1u64;
    }
    proof_range_column_commit(output,source.value.registers_count);
}

extern "C" void capture_value_proof(ValueProofCapture input,
    ValueCaptureKind kind,u32 target,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy) requires nonzero(host.views.empty)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    if(kind!=ValueCaptureKind::Append){
        initialize_proof_record(input.output);
    }
    if(kind==ValueCaptureKind::Cast){
        cast_proof_rows(input.source,input.output,target,host);
    }else if(kind==ValueCaptureKind::Bitcast){
        bitcast_proof_ranges(input.source,target,proof_record_columns(input.output).ranges);
    }else{
        capture_proof_rows(input,kind,host);
    }
}

extern "C" void splat_value_proof(address source,address output,usize width,ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy) {
    initialize_proof_record(output);
    let original=proof_record_columns(source);
    let result=proof_record_columns(output);
    let views=unsafe_position<ProofColumn>(original.views);
    let addresses=unsafe_position<ProofColumn>(original.addresses);
    if(views.count==0u64){
        proof_owned_column_resize(result.views,width,host.views);
    }else{
        proof_owned_column_repeat(result.views,views.rows,width,host.views);
    }
    if(addresses.count!=0u64){
        proof_owned_column_repeat(result.addresses,addresses.rows,width,host.addresses);
    }

    proof_range_column_repeat(result.ranges,proof_range_column_row(original.ranges,0u64),width);
    proof_column_repeat(result.nonzero,ProofColumnKind::Nonzero,
        unsafe_position<ProofColumn>(original.nonzero).rows,width);
    proof_column_repeat(result.domains,ProofColumnKind::Domains,
        unsafe_position<ProofColumn>(original.domains).rows,width);
    origin_rows_resize(result.origins,width);
    condition_slots_resize(result.conditions,width);
    usize component=0u64;
    while(component<width){
        origin_rows_replace_field(result.origins,component,original.origins,0u64);
        condition_slots_replace_field(result.conditions,component,original.conditions,0u64);
        component+=1u64;
    }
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

address append_component_range(address path,CaptureSource source,usize component,address scalar,RangeInput ranges) on cpu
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

extern "C" address declared_range_path(ValueProofSource value,address scalar,RangeInput ranges) on cpu
    requires nonzero(ranges.get) {
    let source=capture_source(value);
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    address path=clause_facts(address_of(empty));
    usize component=0u64;
    while(component<source.value.registers_count){
        path=append_component_range(path,source,component,scalar,ranges);
        component+=1u64;
    }
    return path;
}

extern "C" address observed_range_path(ValueProofSource value,address scalar) on cpu {
    let source=capture_source(value);
    OrderedTree empty=OrderedTree(address(),0u64,0u64,0u64);
    address path=clause_facts(address_of(empty));
    let full=BitRange(0u64,18446744073709551615u64);
    let fallback=unsafe_address(address_bits(address_of(full)));
    let tag=u32(fact_scalar_tag(scalar));
    usize component=0u64;
    while(component<source.value.registers_count){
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
