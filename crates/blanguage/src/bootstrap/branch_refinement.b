module bootstrap.branch_refinement;
import bootstrap.condition_graph;
import bootstrap.condition_slots;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;
import bootstrap.scalar_fold;
import codec.builtin_type;
import codec.scalar_ranges;

bool eligible_binding(BranchBinding binding, cfn<u32,address,usize> scalar) on cpu
    requires nonzero(scalar) {
    if (binding.kind == BranchBindingKind::Eligible) { return true; }
    if (binding.kind != BranchBindingKind::Typed) { return false; }
    usize component = 0u64;
    while (component < binding.count) {
        let kind = scalar_encoding(scalar(binding.ty, component)).kind;
        if (kind == ScalarKind::Boolean || kind == ScalarKind::Signed || kind == ScalarKind::Unsigned) {
            return true;
        }
        component += 1u64;
    }
    return false;
}

void collect_branch_facts(address facts, address environment, address output) on cpu {
    array<FactCursor,2> cursors = array<FactCursor,2>(fact_tree_cursor(facts), fact_tree_cursor(environment));
    let scan = unsafe_address(address_bits(address_of(cursors)));
    while (true) {
        let entry = fact_tree_merge(facts, environment, scan, 2);
        if (entry == address()) { break; }
        let fact = read_fact_fields(entry);
        if (fact.kind == FactKind::Zero || fact.kind == FactKind::NonZero
            || ((fact.kind == FactKind::Minimum || fact.kind == FactKind::Maximum)
                && inspect_fact_scalar(fact.scalar).kind <= 1)) {
            fact_tree_insert(output, entry);
        }
    }
}

extern "C" void refine_branch_bindings(BranchInputs input, BranchBindingHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.scalar) requires nonzero(host.solve)
    requires nonzero(host.publish) requires nonzero(host.apply) {
    BranchSolution solution = BranchSolution(address(), address());
    while (true) {
        let binding = host.next(input.bindings);
        if (binding.kind == BranchBindingKind::End) { return; }
        if (!eligible_binding(binding, host.scalar)) { continue; }
        if (solution.facts == address()) {
            solution = host.solve(input.solution, input.path, input.environment);
            if (solution.facts == address()) { return; }
            OrderedTree delta = OrderedTree(address(), 0u64, 0u64, 0u64);
            let output = unsafe_address(address_bits(address_of(delta)));
            collect_branch_facts(solution.facts, input.environment, output);
            host.publish(input.path, output);
        }
        host.apply(input.bindings, solution);
    }
}

bool has_branch_identity(FactView fact) on cpu {
    return fact.kind != FactKind::Equal && fact.kind != FactKind::NotEqual
        && fact.kind != FactKind::Below && fact.kind != FactKind::Predicate;
}

extern "C" void refine_branch_proof(BranchProofInput input,BranchSolution solution,address columns,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    if (input.mode == BranchProofMode::Registers) {
        origin_rows_bind_registers(input.origins, input.registers, input.width, input.width, RegisterOriginOrder::Missing);
    }
    extend_proof_origins(solution.roots, input.origins);
    FactCursor cursor = fact_tree_cursor(solution.facts);
    while (true) {
        let entry = fact_tree_next(solution.facts, address_of(cursor), 0);
        if (entry == address()) { return; }
        let fact = inspect_fact(entry);
        if (!has_branch_identity(fact)) { continue; }
        usize component = 0u64;
        while (component < input.width) {
            if (origin_list_contains(origin_row(input.origins, component), fact.first)) {
                let target = input.mode == BranchProofMode::Length ? 0u64 : component;
                refine_sparse_proof_fact(columns,target,sparse_proof_scalar(input.scalars,target),fact,grow);
                if (input.mode == BranchProofMode::Length) { break; }
            }
            component += 1u64;
        }
    }
}

address branch_root(address roots, address identity) on cpu {
    let root = find_output_binding(roots, identity);
    return root == address() ? identity : root;
}

extern "C" BranchIndexRange refine_branch_position(BranchSolution solution, usize register,
    BranchIndexRange prior) on cpu {
    let key = make_key_identity(NumericIdentity(IdentityKind::Register, register, 0u64, 0u64));
    let position = branch_root(solution.roots, unsafe_address(address_bits(address_of(key))));
    BranchIndexRange range = prior;
    FactCursor cursor = fact_tree_cursor(solution.facts);
    while (true) {
        let entry = fact_tree_next(solution.facts, address_of(cursor), 0);
        if (entry == address()) { return range; }
        let fact = read_fact_fields(entry);
        if (!has_branch_identity(fact)
            || order_identity(position, branch_root(solution.roots, fact.first)) != 0) { continue; }
        if (fact.kind == FactKind::NonZero) { range.lower = max(range.lower, 1); }
        else if ((fact.kind == FactKind::Minimum || fact.kind == FactKind::Maximum)
                 && fact_scalar_tag(fact.scalar) == BuiltinScalar::U32) {
            if (fact.kind == FactKind::Minimum) { range.lower = max(range.lower, u32(fact.value)); }
            else { range.upper = min(range.upper, u32(fact.value)); }
        }
    }
}

bool numeric_proof_domain(DomainKind kind) on cpu {
    return kind==DomainKind::KnownBits||kind==DomainKind::Upper||kind==DomainKind::Lower
        ||kind==DomainKind::Room||kind==DomainKind::Sum||kind==DomainKind::Shifted
        ||kind==DomainKind::Offset||kind==DomainKind::CommonRange||kind==DomainKind::Computed
        ||kind==DomainKind::Floating;
}

extern "C" ProofDomainView describe_proof_domain(address domain) on cpu {
    let kind=unsafe_position<DomainKind>(domain);
    if(kind==DomainKind::Fixed){
        let count=unsafe_position<u32>(unsafe_address(address_bits(domain)+4u64));
        return ProofDomainView(ProofDomainKind::FixedLength,u64(count));
    }
    if(kind==DomainKind::Data||kind==DomainKind::Tile||kind==DomainKind::View||kind==DomainKind::ApplicationData){
        return ProofDomainView(ProofDomainKind::ResourceLength,0u64);
    }
    if(kind==DomainKind::KnownBits){
        return ProofDomainView(ProofDomainKind::KnownBits,inspect_domain_cast(domain).value);
    }
    if(numeric_proof_domain(kind)){return ProofDomainView(ProofDomainKind::Numeric,0u64);}
    return ProofDomainView(ProofDomainKind::Other,0u64);
}

extern "C" void extend_numeric_proof_domains(address destination,address source) on cpu {
    FactCursor cursor=domain_tree_cursor(source);
    address current=domain_tree_next(source,address_of(cursor),0);
    while(current!=address()){
        if(numeric_proof_domain(unsafe_position<DomainKind>(current))){
            domain_tree_insert(destination,current);
        }
        current=domain_tree_next(source,address_of(cursor),0);
    }
}

extern "C" void restrict_proof_range(address range,u64 lower,u64 upper) on cpu {
    let count=unsafe_position<ProofRangeStorage>(range).count;
    ProofRangeStorage clipped=ProofRangeStorage(0u64,BitRange(0u64,0u64));
    let output=unsafe_address(address_bits(address_of(clipped)));
    range_set_restrict(RangeRecords(proof_range_records(range),count),output,lower,upper);
    proof_range_drop(range);
    unsafe_position<ProofRangeStorage>(range)=clipped;
}

extern "C" void bound_proof_range(address range,u64 limit) on cpu {
    if(limit==0u64){proof_range_drop(range);return;}
    restrict_proof_range(range,0u64,limit-1u64);
}

extern "C" void nonzero_proof_column(address context) on cpu {
    let column=unsafe_position<ProofDomainColumns>(context).nonzero;
    unsafe_position<u8>(column)=u8(1);
}

extern "C" void bound_proof_column(address context,u64 limit) on cpu {
    bound_proof_range(unsafe_position<ProofDomainColumns>(context).range,limit);
}

extern "C" void retain_proof_domain(address context,address domain) on cpu {
    domain_tree_insert(unsafe_position<ProofDomainColumns>(context).domains,domain);
}

void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu {
    let context=unsafe_address(address_bits(address_of(columns)));
    bind_proof_domain(context,domain,ProofDomainHost(c_function(describe_proof_domain),
        c_function(nonzero_proof_column),c_function(bound_proof_column),c_function(retain_proof_domain)));
}

address proof_column_position(address records,usize component,usize stride) on cpu {
    return unsafe_address(address_bits(records)+component*stride);
}

address sparse_proof_domain(address columns,usize component) on cpu {
    let domains=unsafe_position<SparseProofColumns>(columns).domains;
    return component<domains.width ? proof_column_position(domains.records,component,size_of<OrderedTree>()) : address();
}

u32 sparse_proof_scalar(ProofScalarRows rows,usize component) on cpu {
    return u32(unsafe_position<u8>(proof_column_position(rows.records,component,rows.stride)));
}

enum ProofRangeUpdate:u32 { None=0; Clip=1; Bound=2; };
struct SparseProofUpdate {
    address domain;
    ProofRangeUpdate range;
    u64 lower;
    u64 upper;
    bool nonzero;
    u32 deny_branch;
};

extern "C" void request_proof_nonzero(address update) on cpu {
    unsafe_position<SparseProofUpdate>(update).nonzero=true;
}

extern "C" void request_proof_bound(address update,u64 limit) on cpu {
    unsafe_position<SparseProofUpdate>(update).range=ProofRangeUpdate::Bound;
    unsafe_position<SparseProofUpdate>(update).upper=limit;
}

extern "C" void request_proof_domain(address update,address domain) on cpu {
    unsafe_position<SparseProofUpdate>(update).domain=domain;
}

extern "C" void request_proof_condition_denial(address update,u32 branch) on cpu {
    unsafe_position<SparseProofUpdate>(update).deny_branch=branch+1;
}

extern "C" void request_proof_clip(address update,u64 lower,u64 upper) on cpu {
    unsafe_position<SparseProofUpdate>(update).range=ProofRangeUpdate::Clip;
    unsafe_position<SparseProofUpdate>(update).lower=lower;
    unsafe_position<SparseProofUpdate>(update).upper=upper;
}

ProofDomainHost sparse_domain_actions() on cpu {
    return ProofDomainHost(c_function(describe_proof_domain),c_function(request_proof_nonzero),
        c_function(request_proof_bound),c_function(request_proof_domain));
}

void apply_sparse_proof_update(address storage,usize component,SparseProofUpdate update,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    SparseProofColumns columns=unsafe_position<SparseProofColumns>(storage);
    let width=component+1u64;
    if(update.range!=ProofRangeUpdate::None){
        if(unsafe_position<ProofRangeColumn>(columns.ranges).count<width){
            proof_range_column_resize(columns.ranges,width,true);
        }
        let range=proof_range_column_row(columns.ranges,component);
        if(update.range==ProofRangeUpdate::Bound){bound_proof_range(range,update.upper);}
        else{restrict_proof_range(range,update.lower,update.upper);}
    }
    if(update.nonzero){
        if(columns.nonzero.width<width){columns.nonzero=grow(columns.owner,SparseProofColumn::Nonzero,width);}
        unsafe_position<u8>(proof_column_position(columns.nonzero.records,component,1u64))=u8(1);
    }
    if(update.domain!=address()){
        if(columns.domains.width<width){columns.domains=grow(columns.owner,SparseProofColumn::Domains,width);}
        domain_tree_insert(proof_column_position(columns.domains.records,component,size_of<OrderedTree>()),update.domain);
    }
    if(update.deny_branch!=0){
        if(unsafe_position<OrderedTree>(columns.conditions).count<width){condition_slots_resize(columns.conditions,width);}
        condition_slots_deny(columns.conditions,component,update.deny_branch-1);
    }
    unsafe_position<SparseProofColumns>(storage)=columns;
}

extern "C" void bind_sparse_proof_domain(address columns,usize component,address domain,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    SparseProofUpdate update=SparseProofUpdate(address(),ProofRangeUpdate::None,0u64,0u64,false,0);
    let target=unsafe_address(address_bits(address_of(update)));
    bind_proof_domain(target,domain,sparse_domain_actions());
    apply_sparse_proof_update(columns,component,update,grow);
}

extern "C" void refine_sparse_proof_fact(address columns,usize component,u32 scalar,FactView fact,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    SparseProofUpdate update=SparseProofUpdate(address(),ProofRangeUpdate::None,0u64,0u64,false,0);
    let target=unsafe_address(address_bits(address_of(update)));
    refine_proof_fact(target,scalar,fact,ProofRefinementHost(sparse_domain_actions(),
        c_function(request_proof_condition_denial),c_function(request_proof_clip)));
    apply_sparse_proof_update(columns,component,update,grow);
}
