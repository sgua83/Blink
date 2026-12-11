module bootstrap.view_contract_ops;
import blink.windows.native_rows;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;
import bootstrap.canonical_terms;
import bootstrap.condition_evaluation;
import bootstrap.relation_graph;
import bootstrap.view_call_topology;

address clause_always_local() on cpu {
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    return clause_facts(address_of(empty));
}

// ---- CallTopology ----

extern "C" CallTopology create_call_topology(usize count, address context,
    cfn<usize,address,usize> call_count, cfn<usize,address,usize,usize> call_callee,
    u32 with_deps) on cpu
    requires nonzero(call_count) requires nonzero(call_callee)
{
    if (count == 0u64) {
        return CallTopology(0u64, 0u64, 0u64, address(), address(), address(), address(), address(), address());
    }

    address rows = alloc_bytes(u64(count) * size_of<CallRange>());
    Rows callees = empty_rows();
    Rows sites = empty_rows();
    usize fn_idx = 0u64;
    while (fn_idx < count) {
        usize first = usize(callees.count);
        usize ncalls = call_count(context, fn_idx);
        usize site = 0u64;
        while (site < ncalls) {
            usize callee = call_callee(context, fn_idx, site);
            if (callee != WALK_END) {
                if (reserve_one(callees, size_of<usize>())) {
                    unsafe_position<usize>(relation_cell(callees.data, usize(callees.count), size_of<usize>())) = callee;
                    callees.count += 1u64;
                }
                if (reserve_one(sites, size_of<usize>())) {
                    unsafe_position<usize>(relation_cell(sites.data, usize(sites.count), size_of<usize>())) = site;
                    sites.count += 1u64;
                }
            }
            site += 1u64;
        }
        unsafe_position<CallRange>(relation_cell(rows, fn_idx, size_of<CallRange>())) =
            CallRange(first, usize(callees.count));
        fn_idx += 1u64;
    }

    usize edge_count = usize(callees.count);
    CallGraph graph = CallGraph(rows, callees.data, count);
    address ranges = alloc_zeroed(u64(count) * size_of<CallRange>());
    address readers = edge_count == 0u64 ? address() : alloc_zeroed(u64(edge_count) * size_of<CallReader>());
    index_call_readers(graph, sites.data, ranges, readers);

    address components = alloc_zeroed(u64(count) * size_of<CallComponent>());
    address deps = (with_deps != 0 && edge_count != 0u64)
        ? alloc_zeroed(u64(edge_count) * size_of<ViewDependency>())
        : address();
    CallPlan plan = plan_call_components(graph, components, deps);

    address rec_ranges = alloc_zeroed(u64(count) * size_of<CallRange>());
    address rec_members = address();
    if (plan.groups != 0u64) {
        address gcounts = alloc_zeroed(u64(plan.groups) * size_of<usize>());
        usize total_rec = 0u64;
        usize i = 0u64;
        while (i < count) {
            CallComponent c = unsafe_position<CallComponent>(relation_cell(components, i, size_of<CallComponent>()));
            if (c.recursive != 0u64) {
                unsafe_position<usize>(relation_cell(gcounts, c.group, size_of<usize>())) += 1u64;
                total_rec += 1u64;
            }
            i += 1u64;
        }
        if (total_rec != 0u64) {
            rec_members = alloc_bytes(u64(total_rec) * size_of<usize>());
            address gstarts = alloc_zeroed(u64(plan.groups) * size_of<usize>());
            address gcur = alloc_zeroed(u64(plan.groups) * size_of<usize>());
            usize off = 0u64;
            usize g = 0u64;
            while (g < plan.groups) {
                usize sz = unsafe_position<usize>(relation_cell(gcounts, g, size_of<usize>()));
                unsafe_position<usize>(relation_cell(gstarts, g, size_of<usize>())) = off;
                unsafe_position<usize>(relation_cell(gcur, g, size_of<usize>())) = off;
                off += sz;
                g += 1u64;
            }
            i = 0u64;
            while (i < count) {
                CallComponent c = unsafe_position<CallComponent>(relation_cell(components, i, size_of<CallComponent>()));
                if (c.recursive != 0u64) {
                    address cur_slot = relation_cell(gcur, c.group, size_of<usize>());
                    usize pos = unsafe_position<usize>(cur_slot);
                    unsafe_position<usize>(relation_cell(rec_members, pos, size_of<usize>())) = i;
                    unsafe_position<usize>(cur_slot) = pos + 1u64;
                    usize st = unsafe_position<usize>(relation_cell(gstarts, c.group, size_of<usize>()));
                    usize sz = unsafe_position<usize>(relation_cell(gcounts, c.group, size_of<usize>()));
                    unsafe_position<CallRange>(relation_cell(rec_ranges, i, size_of<CallRange>())) =
                        CallRange(st, st + sz);
                }
                i += 1u64;
            }
            free_bytes(gstarts);
            free_bytes(gcur);
        }
        free_bytes(gcounts);
    }

    free_bytes(rows);
    free_bytes(callees.data);
    free_bytes(sites.data);

    return CallTopology(
        count, plan.groups, plan.edges, ranges, readers, components, deps, rec_ranges, rec_members);
}

extern "C" void drop_call_topology(address topo) on cpu {
    CallTopology t = unsafe_position<CallTopology>(topo);
    free_bytes(t.ranges);
    free_bytes(t.readers);
    free_bytes(t.components);
    free_bytes(t.dependencies);
    free_bytes(t.recursive_ranges);
    free_bytes(t.recursive_members);
}

extern "C" void propagate_call_contracts(address topo, address flags) on cpu {
    CallTopology t = unsafe_position<CallTopology>(topo);
    if (t.count == 0u64) { return; }
    address queue = alloc_bytes(u64(t.count) * size_of<usize>());
    usize head = 0u64;
    usize tail = 0u64;
    usize i = 0u64;
    while (i < t.count) {
        if (unsafe_position<u8>(relation_cell(flags, i, 1u64)) != u8(0)) {
            unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = i;
            tail += 1u64;
        }
        i += 1u64;
    }
    while (head < tail) {
        usize callee = unsafe_position<usize>(relation_cell(queue, head, size_of<usize>()));
        head += 1u64;
        CallRange r = unsafe_position<CallRange>(relation_cell(t.ranges, callee, size_of<CallRange>()));
        usize e = r.first;
        while (e < r.end) {
            CallReader rd = unsafe_position<CallReader>(relation_cell(t.readers, e, size_of<CallReader>()));
            address fslot = relation_cell(flags, rd.caller, 1u64);
            if (unsafe_position<u8>(fslot) == u8(0)) {
                unsafe_position<u8>(fslot) = u8(1);
                unsafe_position<usize>(relation_cell(queue, tail, size_of<usize>())) = rd.caller;
                tail += 1u64;
            }
            e += 1u64;
        }
    }
    free_bytes(queue);
}

// ---- Exit Guarantees & Condition Normalization ----

extern "C" EvaluatedCondition normalize_condition(address cond_ptr) on cpu {
    EvaluatedCondition c = unsafe_position<EvaluatedCondition>(cond_ptr);
    address no = canonical_clause(address_of(c.no));
    address yes = canonical_clause(address_of(c.yes));
    return EvaluatedCondition(no, yes);
}

extern "C" EvaluatedCondition collect_exit_guarantee(WalkSlice exits, address failure_ptr,
    cfn<u32,address> query) on cpu requires nonzero(query)
{
    address when_no = address();
    address when_yes = address();
    if (clause_possible(failure_ptr, query) == 0) {
        when_no = clause_impossible();
        when_yes = clause_always_local();
    } else {
        when_no = clause_always_local();
        when_yes = clause_impossible();
        address failure = unsafe_position<address>(failure_ptr);
        usize i = 0u64;
        while (i < exits.count) {
            ExitPathEntry entry = unsafe_position<ExitPathEntry>(
                relation_cell(exits.data, i, size_of<ExitPathEntry>()));
            address joined = combine_clause_both(entry.path, failure);
            u32 possible = clause_possible(address_of(joined), query);
            clause_release(joined);
            if (possible == 0) {
                address next_no = combine_clause_both(when_no, entry.exit.no);
                address next_yes = combine_clause_either(when_yes, entry.exit.yes);
                clause_release(when_no);
                clause_release(when_yes);
                when_no = next_no;
                when_yes = next_yes;
            }
            i += 1u64;
        }
    }
    address norm_no = canonical_clause(address_of(when_no));
    address norm_yes = canonical_clause(address_of(when_yes));
    clause_release(when_no);
    clause_release(when_yes);
    return EvaluatedCondition(norm_no, norm_yes);
}
