module bootstrap.branch_refinement;
import bootstrap.clause_storage;
import bootstrap.condition_required_evaluate;
import bootstrap.condition_slots;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_ranges;
import bootstrap.scalar_values;
import bootstrap.proof_range_storage;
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
    requires nonzero(host.next) requires nonzero(host.scalar) requires nonzero(host.apply) {
    BranchBinding binding = host.next(input.bindings);
    while (binding.kind != BranchBindingKind::End && !eligible_binding(binding, host.scalar)) {
        binding = host.next(input.bindings);
    }
    if (binding.kind == BranchBindingKind::End) { return; }

    let empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    RequiredResult required = RequiredResult(empty, empty);
    let original = unsafe_position<address>(input.path);
    let device = RequiredDeviceHost(address(), cfn<RequiredDeviceOutcome,address,RequiredDeviceRound,address>());
    if (clause_required_result(input.cache, input.path, input.environment, address_of(required), device)
        != RequiredAnswer::Possible) {
        return;
    }
    let solution = BranchSolution(address_of(required.facts), address_of(required.roots));

    OrderedTree delta = OrderedTree(address(), 0u64, 0u64, 0u64);
    let output = address_of(delta);
    collect_branch_facts(solution.facts, input.environment, output);
    let facts = checked_clause_facts(output);
    unsafe_position<address>(input.path) = combine_clause_both(original, facts);
    clause_release(original);
    clause_release(facts);

    host.apply(input.bindings, solution);
    while (true) {
        let next = host.next(input.bindings);
        if (next.kind == BranchBindingKind::End) { break; }
        if (eligible_binding(next, host.scalar)) {
            host.apply(input.bindings, solution);
        }
    }
    fact_tree_clear(address_of(required.facts));
    fact_tree_clear(address_of(required.roots));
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

enum ProofDomainKind:u32 { Other=0; FixedLength=1; ResourceLength=2; KnownBits=3; Numeric=4; };
struct ProofDomainView { ProofDomainKind kind; u64 value; };

ProofDomainView describe_proof_domain(address domain) on cpu {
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

void bind_proof_domain_columns(ProofDomainColumns columns,address domain) on cpu {
    let update=proof_domain_update(domain,describe_proof_domain(domain));
    if(update.nonzero){unsafe_position<u8>(columns.nonzero)=u8(1);}
    if(update.range==ProofRangeUpdate::Bound){bound_proof_range(columns.range,update.upper);}
    domain_tree_insert(columns.domains,domain);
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

SparseProofUpdate proof_domain_update(address domain,ProofDomainView value) on cpu {
    bool bounded=value.kind==ProofDomainKind::FixedLength||value.kind==ProofDomainKind::ResourceLength;
    u64 limit=value.kind==ProofDomainKind::ResourceLength ? 4294967295u64 : value.value;
    bool nonzero=value.kind==ProofDomainKind::KnownBits&&value.value!=0u64;
    return SparseProofUpdate(domain,bounded?ProofRangeUpdate::Bound:ProofRangeUpdate::None,0u64,limit,nonzero,0);
}

SparseProofUpdate proof_fact_update(u32 scalar_code,FactView fact) on cpu {
    SparseProofUpdate update=SparseProofUpdate(address(),ProofRangeUpdate::None,0u64,0u64,false,0);
    ScalarEncoding scalar=scalar_encoding(scalar_code);
    if(fact.kind==FactKind::Boolean&&scalar.kind==ScalarKind::Boolean){
        update.deny_branch=fact.flag==0?2:1;
    }else if(fact.kind==FactKind::Index&&scalar.kind==ScalarKind::Unsigned){
        let value=describe_proof_domain(fact.payload);
        if(scalar.width==32||value.kind==ProofDomainKind::Numeric||value.kind==ProofDomainKind::KnownBits){
            return proof_domain_update(fact.payload,value);
        }
    }else if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){
        if(scalar_code==u32(unsafe_position<u8>(fact.scalar))){
            update.range=ProofRangeUpdate::Clip;
            if(fact.kind==FactKind::Minimum){
                update.lower=fact.value;
                update.upper=fact.mask;
                update.nonzero=scalar.kind!=ScalarKind::Signed&&fact.value!=0u64;
            }else{
                update.upper=fact.value;
            }
        }
    }else if(scalar.kind==ScalarKind::Unsigned||scalar.kind==ScalarKind::Signed){
        if(fact.kind==FactKind::Zero){
            u64 zero=scalar.kind==ScalarKind::Signed ? 1u64<<(u64(scalar.width)-1u64) : 0u64;
            update.range=ProofRangeUpdate::Clip;
            update.lower=zero;
            update.upper=zero;
        }else if(fact.kind==FactKind::NonZero){
            update.nonzero=true;
        }
    }
    return update;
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
    let update=proof_domain_update(domain,describe_proof_domain(domain));
    apply_sparse_proof_update(columns,component,update,grow);
}

extern "C" void refine_sparse_proof_fact(address columns,usize component,u32 scalar,FactView fact,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    apply_sparse_proof_update(columns,component,proof_fact_update(scalar,fact),grow);
}
