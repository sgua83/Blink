module bootstrap.branch_refinement;
import bootstrap.clause_storage;
import bootstrap.condition_required_evaluate;
import bootstrap.fact_key;
import bootstrap.output_bindings;
import bootstrap.ordered_tree;
import bootstrap.proof_columns;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.scalar_values;
import bootstrap.sparse_proof_columns;
import codec.builtin_type;

BranchTarget read_branch_target(address targets, usize index) on cpu {
    return unsafe_position<BranchTarget>(unsafe_address(address_bits(targets) + index * size_of<BranchTarget>()));
}

bool eligible_target(BranchTarget target) on cpu {
    if (target.eligible != 0) { return true; }
    ProofScalarRows scalars = ProofScalarRows(target.scalars, target.scalar_stride);
    usize component = 0u64;
    while (component < target.width) {
        let kind = scalar_encoding(sparse_proof_scalar(scalars, component)).kind;
        if (kind == ScalarKind::Boolean || kind == ScalarKind::Signed || kind == ScalarKind::Unsigned) {
            return true;
        }
        component += 1u64;
    }
    return false;
}

bool any_eligible_target(address targets, usize count) on cpu {
    usize i = 0u64;
    while (i < count) {
        if (eligible_target(read_branch_target(targets, i))) { return true; }
        i += 1u64;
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

bool has_branch_identity(FactView fact) on cpu {
    return fact.kind != FactKind::Equal && fact.kind != FactKind::NotEqual
        && fact.kind != FactKind::Below && fact.kind != FactKind::Predicate;
}

extern "C" void refine_branch_proof(BranchProofInput input,BranchSolution solution,address proof) on cpu {
    address origins = proof_record_columns(proof).origins;
    if (input.mode == BranchProofMode::Registers) {
        origin_rows_bind_registers(origins, input.registers, input.width, input.width, RegisterOriginOrder::Missing);
    }
    extend_proof_origins(solution.roots, origins);
    FactCursor cursor = fact_tree_cursor(solution.facts);
    while (true) {
        let entry = fact_tree_next(solution.facts, address_of(cursor), 0);
        if (entry == address()) { return; }
        let fact = inspect_fact(entry);
        if (!has_branch_identity(fact)) { continue; }
        usize component = 0u64;
        while (component < input.width) {
            if (origin_list_contains(origin_row(origins, component), fact.first)) {
                let target = input.mode == BranchProofMode::Length ? 0u64 : component;
                refine_sparse_proof_fact(proof,target,sparse_proof_scalar(input.scalars,target),fact);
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

BranchIndexRange refine_branch_position(BranchSolution solution, usize register,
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

extern "C" void refine_branch_targets(
    address path, address environment, address cache,
    address targets, usize target_count
) on cpu {
    if (!any_eligible_target(targets, target_count)) { return; }

    let empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    RequiredResult required = RequiredResult(empty, empty);
    let original = unsafe_position<address>(path);
    if (clause_required_result(cache, path, environment, address_of(required))
        != RequiredAnswer::Possible) {
        return;
    }
    let solution = BranchSolution(address_of(required.facts), address_of(required.roots));

    OrderedTree delta = OrderedTree(address(), 0u64, 0u64, 0u64);
    let output = address_of(delta);
    collect_branch_facts(solution.facts, environment, output);
    let facts = checked_clause_facts(output);
    unsafe_position<address>(path) = combine_clause_both(original, facts);
    clause_release(original);
    clause_release(facts);

    usize i = 0u64;
    while (i < target_count) {
        BranchTarget target = read_branch_target(targets, i);
        if (eligible_target(target)) {
            if (target.position_range != address()) {
                unsafe_position<BranchIndexRange>(target.position_range) = refine_branch_position(
                    solution, target.position_register, unsafe_position<BranchIndexRange>(target.position_range)
                );
            }
            usize eff_width = target.mode == BranchProofMode::Registers
                ? target.width
                : unsafe_position<OrderedTree>(proof_record_columns(target.proof).origins).count;
            refine_branch_proof(
                BranchProofInput(target.registers, eff_width, target.mode,
                    ProofScalarRows(target.scalars, target.scalar_stride)),
                solution, target.proof
            );
        }
        i += 1u64;
    }

    fact_tree_clear(address_of(required.facts));
    fact_tree_clear(address_of(required.roots));
}

extern "C" void condition_with_aliases(address cache, address condition, address aliases, address output) on cpu {
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    RequiredResult common = RequiredResult(empty, empty);
    let common_ok = clause_required_result(cache, aliases, address_of(empty), address_of(common));
    AliasCondition source = unsafe_position<AliasCondition>(condition);
    address alias_payload = unsafe_position<address>(aliases);
    usize side = 0u64;
    while (side < 2u64) {
        address case_payload = side == 0u64 ? source.no : source.yes;
        address out_slot = side == 0u64 ? output : unsafe_address(address_bits(output) + size_of<address>());
        address combined = combine_clause_both(case_payload, alias_payload);
        unsafe_position<address>(out_slot) = combined;
        RequiredResult req = RequiredResult(empty, empty);
        let ok = clause_required_result(cache, out_slot, address_of(empty), address_of(req));
        clause_release(combined);
        if (ok == RequiredAnswer::Possible && common_ok == RequiredAnswer::Possible) {
            array<FactCursor, 2> cursors = array<FactCursor, 2>(
                fact_tree_cursor(address_of(req.facts)),
                fact_tree_cursor(address_of(common.facts))
            );
            OrderedTree diff = OrderedTree(address(), 0u64, 0u64, 0u64);
            fact_tree_collect_merge(address_of(req.facts), address_of(common.facts),
                unsafe_address(address_bits(address_of(cursors))), 2, address_of(diff));
            address diff_clause = checked_clause_facts(address_of(diff));
            unsafe_position<address>(out_slot) = combine_clause_both(case_payload, diff_clause);
            clause_release(diff_clause);
        } else {
            unsafe_position<address>(out_slot) = clause_impossible();
        }
        fact_tree_clear(address_of(req.facts));
        fact_tree_clear(address_of(req.roots));
        side += 1u64;
    }
    fact_tree_clear(address_of(common.facts));
    fact_tree_clear(address_of(common.roots));
}
