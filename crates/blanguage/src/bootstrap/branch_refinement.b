module bootstrap.branch_refinement;
import bootstrap.clause_storage;
import bootstrap.condition_required_evaluate;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.scalar_values;
import bootstrap.sparse_proof_columns;
import codec.builtin_type;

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
    if (clause_required_result(input.cache, input.path, input.environment, address_of(required))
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

