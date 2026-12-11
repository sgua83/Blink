module bootstrap.proof_value_ops;
import blink.windows.native_rows;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.scalar_values;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.proof_origins;
import bootstrap.proof_columns;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.condition_slots;
import bootstrap.value_conditions;
import bootstrap.value_proof_capture;
import bootstrap.scalar_fold;
import bootstrap.proof_projection;
import bootstrap.output_bindings;
import bootstrap.predicate_cases_types;
import bootstrap.predicate_cases_domains;
import bootstrap.prefix_facts_types;
import bootstrap.prefix_facts_proof;
import bootstrap.prefix_facts_fields;
import bootstrap.prefix_facts_capture;
import bootstrap.sparse_proof_columns;
import bootstrap.condition_topology;

ProofRangeStorage empty_range_storage() on cpu {
    return ProofRangeStorage(0u64, BitRange(0u64, 0u64));
}

address slot_ptr(address base, usize index, usize stride) on cpu {
    return unsafe_address(address_bits(base) + index * stride);
}

u8 scalar_u8_at(ValueProofSource value, usize component) on cpu {
    return unsafe_position<u8>(slot_ptr(value.scalar_fields, component, value.scalar_stride));
}

u32 scalar_at(ValueProofSource value, usize component) on cpu {
    return u32(scalar_u8_at(value, component));
}

u32 offset_at(address offsets, usize component, usize stride) on cpu {
    return unsafe_position<u32>(slot_ptr(offsets, component, stride));
}

bool scalar_is_integer(u32 scalar) on cpu {
    return scalar != u32(BuiltinScalar::F32) && scalar != u32(BuiltinScalar::F64) && scalar != u32(BuiltinScalar::Bool);
}

u32 scalar_byte_size(u32 scalar) on cpu {
    if (scalar == u32(BuiltinScalar::I8) || scalar == u32(BuiltinScalar::U8) || scalar == u32(BuiltinScalar::Bool)) {
        return 1;
    }
    if (scalar == u32(BuiltinScalar::I16) || scalar == u32(BuiltinScalar::U16)) {
        return 2;
    }
    if (scalar == u32(BuiltinScalar::I64) || scalar == u32(BuiltinScalar::U64) || scalar == u32(BuiltinScalar::F64)) {
        return 8;
    }
    return 4;
}

bool nonzero_flag_at(address proof, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn col = unsafe_position<ProofColumn>(cols.nonzero);
    if (component >= col.count) { return false; }
    return unsafe_position<u8>(slot_ptr(col.rows, component, size_of<u8>())) != u8(0);
}

address domain_row_at(address proof, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn col = unsafe_position<ProofColumn>(cols.domains);
    if (component >= col.count) { return address(); }
    return slot_ptr(col.rows, component, size_of<OrderedTree>());
}

ProofComponentInput value_component_input(ValueProofSource value, usize component, address full_addr) on cpu {
    ProofRecordColumns cols = proof_record_columns(value.proof);
    ProofRangeColumn ranges = unsafe_position<ProofRangeColumn>(cols.ranges);
    address records = full_addr;
    u64 count = 1u64;
    if (component < ranges.count) {
        address storage = proof_range_column_row(cols.ranges, component);
        ProofRangeStorage st = unsafe_position<ProofRangeStorage>(storage);
        records = proof_range_records(storage);
        count = st.count;
    }
    u32 is_const = value.constants != address() ? 1 : 0;
    u64 bits = is_const != 0 ? unsafe_position<u64>(slot_ptr(value.constants, component, size_of<u64>())) : 0u64;
    return ProofComponentInput(records, count, bits, is_const);
}

bool component_nonzero_local(ValueProofSource value, usize component, address full_addr) on cpu {
    if (value.constants != address()) {
        return unsafe_position<u64>(slot_ptr(value.constants, component, size_of<u64>())) != 0u64;
    }
    if (nonzero_flag_at(value.proof, component)) { return true; }
    ProofRangeStorage tmp = empty_range_storage();
    address tmp_addr = unsafe_address(address_bits(address_of(tmp)));
    bool nz = proof_component_ranges(
        scalar_at(value, component),
        value_component_input(value, component, full_addr),
        false,
        true,
        tmp_addr
    );
    proof_range_drop(tmp_addr);
    return nz;
}

IdentityKey register_identity(ValueProofSource value, usize component) on cpu {
    usize reg = unsafe_position<usize>(slot_ptr(value.registers, component, size_of<usize>()));
    return make_key_identity(NumericIdentity(IdentityKind::Register, u64(reg), 0u64, 0u64));
}

IdentityKey value_component_identity(ValueProofSource value, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(value.proof);
    OriginStorageView rows = origin_storage_view(cols.origins);
    if (component < rows.count) {
        address entry = origin_list_get(origin_row(cols.origins, component), 0u64);
        if (entry != address()) {
            return unsafe_position<IdentityKey>(entry);
        }
    }
    return register_identity(value, component);
}

BitRange component_hull_local(ValueProofSource value, usize component, address full_addr) on cpu {
    ProofRangeStorage tmp = empty_range_storage();
    address tmp_addr = unsafe_address(address_bits(address_of(tmp)));
    proof_component_ranges(
        scalar_at(value, component),
        value_component_input(value, component, full_addr),
        nonzero_flag_at(value.proof, component),
        false,
        tmp_addr
    );
    ProofRangeStorage st = unsafe_position<ProofRangeStorage>(tmp_addr);
    BitRange hull = proof_range_hull(RangeRecords(proof_range_records(tmp_addr), st.count));
    proof_range_drop(tmp_addr);
    return hull;
}

void mark_proof_domain(address proof, usize component, address domain_key) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn col = unsafe_position<ProofColumn>(cols.domains);
    if (component >= col.count) {
        proof_column_resize(cols.domains, ProofColumnKind::Domains, component + 1u64);
    }
    address cell = domain_row_at(proof, component);
    domain_tree_insert(cell, domain_key);
}

address ensure_proof_domain_cell(address proof, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn col = unsafe_position<ProofColumn>(cols.domains);
    if (component >= col.count) {
        proof_column_resize(cols.domains, ProofColumnKind::Domains, component + 1u64);
    }
    return domain_row_at(proof, component);
}

extern "C" bool proof_is_nonzero(ValueProofSource value, u32 is_numeric_or_cfn) on cpu {
    if (is_numeric_or_cfn == 0 || value.registers_count == 0u64) { return false; }
    if (!scalar_is_integer(scalar_at(value, 0u64))) { return false; }
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    usize i = 0u64;
    while (i < value.registers_count) {
        if (!component_nonzero_local(value, i, full_addr)) { return false; }
        i += 1u64;
    }
    return true;
}

extern "C" bool proof_nonzero_bytes(ValueProofSource value, address offsets, u32 offset, u32 size,
    address path, cfn<u32, address> query) on cpu requires nonzero(query) {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns cols = proof_record_columns(value.proof);
    OriginStorageView origin_rows = origin_storage_view(cols.origins);
    OrderedTree zero = OrderedTree(address(), 0u64, 0u64, 0u64);
    address zero_addr = unsafe_address(address_bits(address_of(zero)));
    clause_retain(path);
    address cur_path = path;
    usize component = 0u64;
    while (component < value.registers_count) {
        u32 sc = scalar_at(value, component);
        u32 at = offset_at(offsets, component, value.scalar_stride);
        u32 sb = scalar_byte_size(sc);
        if (scalar_is_integer(sc) && at >= offset && at + sb <= offset + size) {
            if (component_nonzero_local(value, component, full_addr)) {
                clause_release(cur_path);
                fact_tree_clear(zero_addr);
                return true;
            }
            address cond = condition_field(cols.conditions, component);
            if (cond != address()) {
                ProofConditionCases cc = borrowed_condition_cases(cond);
                address next_path = combine_clause_both(cur_path, cc.no);
                clause_release(cur_path);
                cur_path = next_path;
            }
            if (component < origin_rows.count) {
                address row = origin_row(cols.origins, component);
                OrderedTree row_tree = unsafe_position<OrderedTree>(row);
                usize j = 0u64;
                while (j < row_tree.count) {
                    address id = origin_list_get(row, j);
                    append_proof_fact(zero_addr, FactView(1, FactKind::Zero, id, address(), address(), address(), 0u64, 0u64, 0, 0));
                    j += 1u64;
                }
            }
            IdentityKey reg_id = register_identity(value, component);
            append_proof_fact(zero_addr, FactView(1, FactKind::Zero, unsafe_address(address_bits(address_of(reg_id))), address(), address(), address(), 0u64, 0u64, 0, 0));
        }
        component += 1u64;
    }
    if (unsafe_position<OrderedTree>(zero_addr).count == 0u64) {
        clause_release(cur_path);
        return false;
    }
    address f_clause = clause_facts(zero_addr);
    address combined = combine_clause_both(cur_path, f_clause);
    clause_release(cur_path);
    clause_release(f_clause);
    u32 poss = clause_possible(address_of(combined), query);
    clause_release(combined);
    return poss == 0;
}

extern "C" void proof_retain_payload_nonzero(ValueProofSource target, address target_offsets,
    ValueProofSource payload, address payload_offsets, u32 offset) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    OrderedTree empty_t = OrderedTree(address(), 0u64, 0u64, 0u64);
    address required = clause_facts(unsafe_address(address_bits(address_of(empty_t))));
    usize component = 0u64;
    while (component < payload.registers_count) {
        u32 sc = scalar_at(payload, component);
        u32 at = offset_at(payload_offsets, component, payload.scalar_stride);
        u32 sb = scalar_byte_size(sc);
        if (scalar_is_integer(sc) && sb > 4 && component_nonzero_local(payload, component, full_addr)) {
            address either = clause_impossible();
            usize word = 1u64;
            while (word < target.registers_count) {
                u32 part_s = scalar_at(target, word);
                u32 pos = offset_at(target_offsets, word, target.scalar_stride);
                u32 pb = scalar_byte_size(part_s);
                if (pos >= offset + at && pos + pb <= offset + at + sb) {
                    OrderedTree one = OrderedTree(address(), 0u64, 0u64, 0u64);
                    address one_addr = unsafe_address(address_bits(address_of(one)));
                    IdentityKey reg_id = register_identity(target, word);
                    append_proof_fact(one_addr, FactView(1, FactKind::NonZero, unsafe_address(address_bits(address_of(reg_id))), address(), address(), address(), 0u64, 0u64, 0, 0));
                    address fc = clause_facts(one_addr);
                    address ne = combine_clause_either(either, fc);
                    clause_release(either);
                    clause_release(fc);
                    either = ne;
                }
                word += 1u64;
            }
            address nr = combine_clause_both(required, either);
            clause_release(required);
            clause_release(either);
            required = nr;
        }
        component += 1u64;
    }
    SourceNode sn = clause_source(address_of(required));
    if (sn.kind == u32(StoredClauseKind::Facts) && sn.empty != 0) {
        clause_release(required);
        return;
    }
    ProjectionCases cases = capture_value_cases(target, 0u64);
    address c0 = combine_clause_both(cases.no, required);
    address c1 = combine_clause_both(cases.yes, required);
    clause_release(cases.no);
    clause_release(cases.yes);
    clause_release(required);
    ProofRecordColumns t_cols = proof_record_columns(target.proof);
    condition_slots_resize(t_cols.conditions, target.registers_count);
    condition_slots_set(t_cols.conditions, 0u64, condition_payload(ProofConditionCases(c0, c1)));
}

extern "C" void proof_unsigned_bounds(address proof, usize component, address out_min, address out_max) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofRangeColumn ranges = unsafe_position<ProofRangeColumn>(cols.ranges);
    RangeRecords rr = RangeRecords(unsafe_address(address_bits(address_of(full))), 1u64);
    if (component < ranges.count) {
        address storage = proof_range_column_row(cols.ranges, component);
        ProofRangeStorage st = unsafe_position<ProofRangeStorage>(storage);
        rr = RangeRecords(proof_range_records(storage), st.count);
    }
    BitRange hull = proof_range_projected_hull(rr, RangeSetProjection(0u64, 4294967295u64, 0u64, 0));
    u64 lo = hull.lower;
    if (nonzero_flag_at(proof, component) && lo == 0u64) { lo = 1u64; }
    unsafe_position<u32>(out_min) = u32(lo);
    unsafe_position<u32>(out_max) = u32(hull.upper);
}

extern "C" u32 proof_value_u32_bound(ValueProofSource value, u32 is_u32, u32 upper) on cpu {
    if (is_u32 == 0) { return upper != 0 ? 4294967295 : 0; }
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    BitRange hull = component_hull_local(value, 0u64, unsafe_address(address_bits(address_of(full))));
    return upper != 0 ? u32(hull.upper) : u32(hull.lower);
}

extern "C" void proof_merge_missing_origins(address dest_proof, address src_proof, usize width) on cpu {
    ProofRecordColumns d_cols = proof_record_columns(dest_proof);
    ProofRecordColumns s_cols = proof_record_columns(src_proof);
    origin_rows_resize(d_cols.origins, width);
    OriginStorageView s_rows = origin_storage_view(s_cols.origins);
    usize n = width < s_rows.count ? width : s_rows.count;
    usize i = 0u64;
    while (i < n) {
        address d_row = origin_row(d_cols.origins, i);
        if (origin_list_get(d_row, 0u64) == address()) {
            address first = origin_list_get(origin_row(s_cols.origins, i), 0u64);
            if (first != address()) {
                origin_list_insert(d_row, 0u64, first);
            }
        }
        i += 1u64;
    }
}

void bound_below_source(address target_proof, usize component, u64 maximum,
    address src_proof, usize src_at, u64 minimum, address identity_addr) on cpu {
    if (maximum <= minimum) {
        u32 distance = u32(minimum - maximum);
        IndexDomainKey dk;
        address dk_addr = unsafe_address(address_bits(address_of(dk)));
        write_domain_bound(dk_addr, DomainKind::Upper, identity_addr, distance);
        address cell = ensure_proof_domain_cell(target_proof, component);
        domain_tree_insert(cell, dk_addr);
        address src_dom = domain_row_at(src_proof, src_at);
        if (src_dom != address()) {
            impl_index_domains_below(src_dom, cell, distance != 0 ? 1 : 0);
        }
    }
}

extern "C" void proof_bound_value(ValueProofSource target, address env_sources, usize env_count,
    u32 has_global, address global_proof, usize global_reg) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    usize component = 0u64;
    while (component < target.registers_count) {
        if (scalar_at(target, component) == u32(BuiltinScalar::U32)) {
            u64 maximum = component_hull_local(target, component, full_addr).upper;
            usize s = 0u64;
            while (s < env_count) {
                ValueProofSource src = unsafe_position<ValueProofSource>(slot_ptr(env_sources, s, size_of<ValueProofSource>()));
                usize at = 0u64;
                while (at < src.registers_count) {
                    if (scalar_at(src, at) == u32(BuiltinScalar::U32)) {
                        u64 minimum = component_hull_local(src, at, full_addr).lower;
                        IdentityKey id = value_component_identity(src, at);
                        bound_below_source(target.proof, component, maximum, src.proof, at, minimum, unsafe_address(address_bits(address_of(id))));
                    }
                    at += 1u64;
                }
                s += 1u64;
            }
            if (has_global != 0) {
                u32 g_min = 0;
                u32 g_max = 0;
                address g_min_addr = unsafe_address(address_bits(address_of(g_min)));
                proof_unsigned_bounds(global_proof, 0u64, g_min_addr, unsafe_address(address_bits(address_of(g_max))));
                IdentityKey g_id = make_key_identity(NumericIdentity(IdentityKind::Register, u64(global_reg), 0u64, 0u64));
                bound_below_source(target.proof, component, maximum, global_proof, 0u64, u64(unsafe_position<u32>(g_min_addr)), unsafe_address(address_bits(address_of(g_id))));
            }
        }
        component += 1u64;
    }
}

address root_of_identity(address roots, address id) on cpu {
    address mapped = find_output_binding(roots, id);
    return mapped != address() ? mapped : id;
}

extern "C" bool proof_integer_below_ranges(address roots, address source_id, u32 scalar,
    address env_sources, usize env_count, address out_ranges) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    bool found = false;
    usize s = 0u64;
    while (s < env_count) {
        ValueProofSource src = unsafe_position<ValueProofSource>(slot_ptr(env_sources, s, size_of<ValueProofSource>()));
        ProofRecordColumns cols = proof_record_columns(src.proof);
        OriginStorageView origin_rows = origin_storage_view(cols.origins);
        usize component = 0u64;
        while (component < src.registers_count) {
            if (scalar_at(src, component) == scalar) {
                bool matches = false;
                bool has_origins = false;
                if (component < origin_rows.count) {
                    address row = origin_row(cols.origins, component);
                    OrderedTree row_tree = unsafe_position<OrderedTree>(row);
                    if (row_tree.count > 0u64) {
                        has_origins = true;
                        usize j = 0u64;
                        while (j < row_tree.count) {
                            address entry = origin_list_get(row, j);
                            if (order_identity(root_of_identity(roots, entry), source_id) == 0) {
                                matches = true;
                                break;
                            }
                            j += 1u64;
                        }
                    }
                }
                if (!has_origins && src.registers != address()) {
                    IdentityKey id = value_component_identity(src, component);
                    if (order_identity(root_of_identity(roots, unsafe_address(address_bits(address_of(id)))), source_id) == 0) {
                        matches = true;
                    }
                }
                if (matches) {
                    ProofRangeStorage inc = empty_range_storage();
                    address inc_addr = unsafe_address(address_bits(address_of(inc)));
                    if (src.registers != address()) {
                        proof_component_ranges(scalar, value_component_input(src, component, full_addr), nonzero_flag_at(src.proof, component), false, inc_addr);
                    } else {
                        ElementProofView ev = borrowed_element_proof(cols, component, full_addr);
                        proof_component_ranges(scalar, ProofComponentInput(ev.ranges, ev.count, 0u64, 0), ev.nonzero != 0, false, inc_addr);
                    }
                    if (!found) {
                        unsafe_position<ProofRangeStorage>(out_ranges) = unsafe_position<ProofRangeStorage>(inc_addr);
                        found = true;
                    } else {
                        ProofRangeStorage merged = empty_range_storage();
                        address merged_addr = unsafe_address(address_bits(address_of(merged)));
                        ProofRangeStorage cur_st = unsafe_position<ProofRangeStorage>(out_ranges);
                        ProofRangeStorage inc_st = unsafe_position<ProofRangeStorage>(inc_addr);
                        range_set_intersection(
                            RangeRecords(proof_range_records(out_ranges), cur_st.count),
                            RangeRecords(proof_range_records(inc_addr), inc_st.count),
                            merged_addr
                        );
                        proof_range_drop(out_ranges);
                        proof_range_drop(inc_addr);
                        unsafe_position<ProofRangeStorage>(out_ranges) = unsafe_position<ProofRangeStorage>(merged_addr);
                    }
                }
            }
            component += 1u64;
        }
        s += 1u64;
    }
    return found;
}

extern "C" void proof_element_operand(u32 is_constant, address id, u64 bits, u32 lower, u32 upper,
    address output) on cpu {
    initialize_proof_record(output);
    ProofRecordColumns cols = proof_record_columns(output);
    u64 lo = is_constant != 0 ? u64(u32(bits)) : u64(lower);
    u64 hi = is_constant != 0 ? u64(u32(bits)) : u64(upper);
    ProofRangeStorage st = empty_range_storage();
    address st_addr = unsafe_address(address_bits(address_of(st)));
    range_set_interval(st_addr, lo, hi);
    proof_range_column_push(cols.ranges, st_addr);
    if (is_constant == 0) {
        origin_rows_resize(cols.origins, 1u64);
        origin_list_insert(origin_row(cols.origins, 0u64), 0u64, id);
        OrderedTree nz_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
        address nz_addr = unsafe_address(address_bits(address_of(nz_tree)));
        append_proof_fact(nz_addr, FactView(1, FactKind::NonZero, id, address(), address(), address(), 0u64, 0u64, 0, 0));
        address yes_c = clause_facts(nz_addr);
        OrderedTree z_tree = OrderedTree(address(), 0u64, 0u64, 0u64);
        address z_addr = unsafe_address(address_bits(address_of(z_tree)));
        append_proof_fact(z_addr, FactView(1, FactKind::Zero, id, address(), address(), address(), 0u64, 0u64, 0, 0));
        address no_c = clause_facts(z_addr);
        condition_slots_resize(cols.conditions, 1u64);
        condition_slots_set(cols.conditions, 0u64, condition_payload(ProofConditionCases(no_c, yes_c)));
    } else {
        OrderedTree empty_t = OrderedTree(address(), 0u64, 0u64, 0u64);
        address ok_c = clause_facts(unsafe_address(address_bits(address_of(empty_t))));
        address imp_c = clause_impossible();
        address no_c = bits != 0u64 ? imp_c : ok_c;
        address yes_c = bits != 0u64 ? ok_c : imp_c;
        condition_slots_resize(cols.conditions, 1u64);
        condition_slots_set(cols.conditions, 0u64, condition_payload(ProofConditionCases(no_c, yes_c)));
    }
}

extern "C" void proof_common_tile_published(ValueProofSource value, address comp_indices, usize count,
    ElementProjectionHost host, address output) on cpu requires nonzero(host.target) {
    initialize_proof_record(output);
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns cols = proof_record_columns(output);
    proof_range_column_reserve(cols.ranges, count);
    proof_column_resize(cols.domains, ProofColumnKind::Domains, count);
    usize component = 0u64;
    while (component < count) {
        usize src_idx = unsafe_position<usize>(slot_ptr(comp_indices, component, size_of<usize>()));
        ProofRangeStorage st = empty_range_storage();
        address st_addr = unsafe_address(address_bits(address_of(st)));
        proof_component_ranges(
            scalar_at(value, src_idx),
            value_component_input(value, src_idx, full_addr),
            nonzero_flag_at(value.proof, src_idx),
            false,
            st_addr
        );
        proof_range_column_push(cols.ranges, st_addr);
        address dom = domain_row_at(value.proof, src_idx);
        if (dom != address()) {
            impl_project_element_domains(output, component, dom, host);
        }
        component += 1u64;
    }
}

extern "C" void proof_unsigned_interval(u32 minimum, u32 maximum, address output) on cpu {
    initialize_proof_record(output);
    ProofRecordColumns cols = proof_record_columns(output);
    ProofRangeStorage st = empty_range_storage();
    address st_addr = unsafe_address(address_bits(address_of(st)));
    range_set_interval(st_addr, u64(minimum), u64(maximum));
    proof_range_column_push(cols.ranges, st_addr);
}

RangeRecords proof_interval_records(address ranges_col, usize component, address full_range) on cpu {
    ProofRangeColumn col = unsafe_position<ProofRangeColumn>(ranges_col);
    if (component >= col.count) {
        return RangeRecords(full_range, 1u64);
    }
    address st = proof_range_column_row(ranges_col, component);
    return RangeRecords(proof_range_records(st), unsafe_position<ProofRangeStorage>(st).count);
}

extern "C" void proof_unsigned_shifted(address proof, IntegerWide lower, IntegerWide upper, address output) on cpu {
    initialize_proof_record(output);
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns src_cols = proof_record_columns(proof);
    RangeRecords rr = proof_interval_records(src_cols.ranges, 0u64, full_addr);
    u32 nz = nonzero_flag_at(proof, 0u64) ? 1 : 0;
    ProofRecordColumns out_cols = proof_record_columns(output);
    ProofRangeStorage st = empty_range_storage();
    address st_addr = unsafe_address(address_bits(address_of(st)));
    loop_shift_ranges(rr, st_addr, lower, upper, nz);
    proof_range_column_push(out_cols.ranges, st_addr);
}

extern "C" void proof_unsigned_reflected(address proof, u32 amount, address output) on cpu {
    initialize_proof_record(output);
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns src_cols = proof_record_columns(proof);
    RangeRecords rr = proof_interval_records(src_cols.ranges, 0u64, full_addr);
    ProofRecordColumns out_cols = proof_record_columns(output);
    ProofRangeStorage st = empty_range_storage();
    address st_addr = unsafe_address(address_bits(address_of(st)));
    loop_reflect_ranges(rr, st_addr, amount);
    proof_range_column_push(out_cols.ranges, st_addr);
}

extern "C" bool proof_value_component_ranges(ValueProofSource value, usize component, bool check_zero,
    address output) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    return proof_component_ranges(
        scalar_at(value, component),
        value_component_input(value, component, full_addr),
        nonzero_flag_at(value.proof, component),
        check_zero,
        output
    );
}

extern "C" void proof_value_component_observation(ValueProofSource value, usize component, address output,
    cfn<void, address, BitRange> append) on cpu requires nonzero(append) {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    proof_component_observation(
        scalar_at(value, component),
        value_component_input(value, component, full_addr),
        nonzero_flag_at(value.proof, component),
        output,
        append
    );
}

extern "C" KnownProofValue proof_known_component(address proof, u32 scalar, usize component,
    cfn<bool, address, u32> possible) on cpu requires nonzero(possible) {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns cols = proof_record_columns(proof);
    RangeRecords rr = proof_interval_records(cols.ranges, component, full_addr);
    address cond_payload = condition_field(cols.conditions, component);
    if (cond_payload != address()) {
        ProofConditionCases cases = borrowed_condition_cases(cond_payload);
        return proof_known_value(scalar, rr.records, rr.count,
            unsafe_address(address_bits(address_of(cases))), possible);
    }
    return proof_known_value(scalar, rr.records, rr.count, address(), possible);
}

extern "C" KnownProofValue proof_known_boolean(address condition,
    cfn<bool, address, u32> possible) on cpu requires nonzero(possible) {
    return proof_known_value(u32(BuiltinScalar::Bool), address(), 0u64, condition, possible);
}

void merge_inherited_slot(address exact, address output, usize component) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns ec = proof_record_columns(exact);
    ProofRecordColumns oc = proof_record_columns(output);
    if (unsafe_position<ProofRangeColumn>(ec.ranges).count == 0u64) {
        proof_range_column_resize(ec.ranges, 1u64, true);
    }
    RangeRecords exact_rr = proof_interval_records(ec.ranges, 0u64, full_addr);
    RangeRecords out_rr = proof_interval_records(oc.ranges, component, full_addr);
    ProofRangeStorage merged = empty_range_storage();
    address merged_addr = unsafe_address(address_bits(address_of(merged)));
    range_set_intersection(exact_rr, out_rr, merged_addr);
    address exact_range_slot = proof_range_column_row(ec.ranges, 0u64);
    proof_range_drop(exact_range_slot);
    unsafe_position<ProofRangeStorage>(exact_range_slot) = unsafe_position<ProofRangeStorage>(merged_addr);

    address out_dom = domain_row_at(output, component);
    if (out_dom != address()) {
        if (unsafe_position<ProofColumn>(ec.domains).count == 0u64) {
            proof_column_resize(ec.domains, ProofColumnKind::Domains, 1u64);
        }
        domain_tree_append(domain_row_at(exact, 0u64), out_dom);
    }
}

void drop_proof_record(address proof, ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    ProofRecordColumns cols = proof_record_columns(proof);
    origin_rows_clear(cols.origins);
    condition_slots_clear(cols.conditions);
    proof_range_column_clear(cols.ranges);
    proof_column_clear(cols.nonzero, ProofColumnKind::Nonzero);
    proof_column_clear(cols.domains, ProofColumnKind::Domains);
    proof_owned_column_clear(cols.views, host.views);
    proof_owned_column_clear(cols.addresses, host.addresses);
}

extern "C" void proof_apply_inherited_origins(address output, ValueProofSource left, ValueProofSource right,
    usize count, address origins, ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.copy)
    requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.copy)
    requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    usize component = 0u64;
    while (component < count) {
        u8 orig = unsafe_position<u8>(slot_ptr(origins, component, size_of<u8>()));
        if (orig == u8(1) || orig == u8(2)) {
            ValueProofSource src = orig == u8(1) ? left : right;
            if (src.registers_count != 0u64) {
                usize src_idx = component % src.registers_count;
                ProofRecord exact;
                address exact_addr = unsafe_address(address_bits(address_of(exact)));
                capture_value_proof(
                    ValueProofCapture(src, exact_addr, address_of(src_idx), 1u64, 0u64),
                    ValueCaptureKind::Projected, 0, host
                );
                merge_inherited_slot(exact_addr, output, component);
                impl_move_proof_fields(output, exact_addr, address_of(component), 1u64, count, 0, host);
                drop_proof_record(exact_addr, host);
            }
        }
        component += 1u64;
    }
}

bool application_sources_alias(address left, usize left_count, address right, usize right_count) on cpu {
    usize i = 0u64;
    while (i < left_count) {
        address lhs = slot_ptr(left, i, size_of<IdentityKey>());
        usize j = 0u64;
        while (j < right_count) {
            if (order_identity(lhs, slot_ptr(right, j, size_of<IdentityKey>())) == 0) { return true; }
            j += 1u64;
        }
        i += 1u64;
    }
    return false;
}

bool application_word_in(address changed, usize changed_count, u32 word) on cpu {
    usize i = 0u64;
    while (i < changed_count) {
        if (unsafe_position<u32>(slot_ptr(changed, i, size_of<u32>())) == word) { return true; }
        i += 1u64;
    }
    return false;
}

extern "C" void proof_forget_application_writes(address sources, usize source_count,
    address changed, usize changed_count, address targets, usize target_count,
    ProofStorageRows host) on cpu
    requires nonzero(host.views.stride) requires nonzero(host.views.empty) requires nonzero(host.views.drop)
    requires nonzero(host.addresses.stride) requires nonzero(host.addresses.empty) requires nonzero(host.addresses.drop) {
    if (source_count == 0u64 || changed_count == 0u64 || target_count == 0u64) { return; }
    TraversalStack components = TraversalStack(address(), 0u64, 0u64);
    usize t = 0u64;
    while (t < target_count) {
        ApplicationWriteTarget target = unsafe_position<ApplicationWriteTarget>(
            slot_ptr(targets, t, size_of<ApplicationWriteTarget>())
        );
        if (application_sources_alias(target.sources, target.source_count, sources, source_count)) {
            components.length = 0u64;
            usize c = 0u64;
            while (c < target.word_count) {
                u32 word = unsafe_position<u32>(slot_ptr(target.words, c, size_of<u32>()));
                if (application_word_in(changed, changed_count, word)) {
                    unsafe_position<usize>(traversal_append(components, size_of<usize>())) = c;
                }
                c += 1u64;
            }
            if (components.length != 0u64) {
                impl_forget_proof_fields(target.proof, components.records, components.length, target.width, host);
                unsafe_position<u8>(target.uniform) = u8(0);
            }
        }
        t += 1u64;
    }
    traversal_stack_drop(components);
}

ProofConditionCases constant_condition_cases(bool truth) on cpu {
    OrderedTree empty = OrderedTree(address(), 0u64, 0u64, 0u64);
    address ok = clause_facts(address_of(empty));
    address imp = clause_impossible();
    return truth ? ProofConditionCases(imp, ok) : ProofConditionCases(ok, imp);
}

ProofConditionCases logical_condition_cases(ProofConditionCases left, ProofConditionCases right, u32 any) on cpu {
    if (any != 0) {
        return ProofConditionCases(combine_clause_both(left.no, right.no), combine_clause_either(left.yes, right.yes));
    }
    return ProofConditionCases(combine_clause_either(left.no, right.no), combine_clause_both(left.yes, right.yes));
}

extern "C" ProofConditionCases proof_condition_logical(address left, address right, u32 any) on cpu {
    return logical_condition_cases(
        unsafe_position<ProofConditionCases>(left),
        unsafe_position<ProofConditionCases>(right),
        any
    );
}

extern "C" ProofConditionCases proof_nonzero_value_condition(ValueProofSource value, u32 is_numeric_or_cfn) on cpu {
    if (proof_is_nonzero(value, is_numeric_or_cfn)) { return constant_condition_cases(true); }
    usize i = 0u64;
    while (i < value.registers_count) {
        u8 sc = scalar_u8_at(value, i);
        u64 zero = inspect_fact_scalar(address_of(sc)).bias;
        ProofRangeStorage r = empty_range_storage();
        address r_addr = unsafe_address(address_bits(address_of(r)));
        proof_value_component_ranges(value, i, false, r_addr);
        ProofRangeSpan sp = proof_range_span(r_addr);
        bool is_zero = sp.count == 1u64;
        if (is_zero) {
            BitRange item = proof_range_record(sp.rows, 0u64);
            is_zero = item.lower == zero && item.upper == zero;
        }
        proof_range_drop(r_addr);
        if (is_zero) { return constant_condition_cases(false); }
        i += 1u64;
    }
    ProofConditionCases acc = constant_condition_cases(true);
    i = 0u64;
    while (i < value.registers_count) {
        ProjectionCases comp = capture_value_cases(value, i);
        ProofConditionCases next = logical_condition_cases(acc, ProofConditionCases(comp.no, comp.yes), 0);
        clause_release(acc.no);
        clause_release(acc.yes);
        clause_release(comp.no);
        clause_release(comp.yes);
        acc = next;
        i += 1u64;
    }
    return acc;
}

extern "C" void proof_bind_output(address source_proof, u32 has_value, ValueProofSource value,
    address bindings, address output_proof) on cpu {
    initialize_proof_record(output_proof);
    ProofRecordColumns src = proof_record_columns(source_proof);
    ProofRecordColumns dst = proof_record_columns(output_proof);
    bind_output_origins_column(src.origins, dst.origins,
        has_value != 0 ? value.registers : address(),
        has_value != 0 ? value.registers_count : 0u64,
        has_value, bindings);
    ProofColumn src_doms = unsafe_position<ProofColumn>(src.domains);
    if (src_doms.count != 0u64) {
        address mapped_doms = proof_column_resize(dst.domains, ProofColumnKind::Domains, src_doms.count);
        bind_output_domains_column(src_doms.rows, mapped_doms, src_doms.count, bindings);
    }
    if (has_value != 0) {
        proof_range_column_reserve(dst.ranges, value.registers_count);
        proof_column_reserve(dst.nonzero, value.registers_count, size_of<u8>());
        OrderedTree captured = OrderedTree(address(), 0u64, 0u64, 0u64);
        address cap_slots = unsafe_address(address_bits(address_of(captured)));
        usize component = 0u64;
        while (component < value.registers_count) {
            ProofRangeStorage st = empty_range_storage();
            address st_addr = unsafe_address(address_bits(address_of(st)));
            bool nz = proof_value_component_ranges(value, component, true, st_addr);
            proof_range_column_push(dst.ranges, st_addr);
            u8 nz_byte = nz ? u8(1) : u8(0);
            proof_column_push(dst.nonzero, unsafe_address(address_bits(address_of(nz_byte))), size_of<u8>());
            condition_slots_push(cap_slots, capture_value_condition(value, component));
            component += 1u64;
        }
        rename_condition_slots(dst.conditions, cap_slots, bindings);
        condition_slots_clear(cap_slots);
    } else {
        proof_range_column_copy(src.ranges, dst.ranges);
        proof_column_copy(src.nonzero, dst.nonzero, ProofColumnKind::Nonzero);
        rename_condition_slots(dst.conditions, src.conditions, bindings);
    }
}

bool index_resource_length_key(address key, address target) on cpu {
    let requested = unsafe_position<DomainKind>(target);
    DomainKind length;
    usize bytes = 0u64;
    if (requested == DomainKind::Data || requested == DomainKind::DataLength) {
        length = DomainKind::DataLength;
        bytes = size_of<usize>();
    } else if (requested == DomainKind::Tile || requested == DomainKind::TileLength) {
        length = DomainKind::TileLength;
    } else if (requested == DomainKind::View || requested == DomainKind::ViewLength) {
        length = DomainKind::ViewLength;
        bytes = 3u64 * size_of<NumericIdentity>();
    } else if (requested == DomainKind::ApplicationData || requested == DomainKind::ApplicationLength) {
        length = DomainKind::ApplicationLength;
        bytes = size_of<NumericIdentity>();
    } else {
        return false;
    }
    unsafe_position<DomainKind>(key) = length;
    if (bytes != 0u64) {
        copy_bytes(unsafe_address(address_bits(key) + 8u64),
            unsafe_address(address_bits(target) + 8u64), bytes);
    }
    return true;
}

u32 proof_u32_minimum(address proof, usize component) on cpu {
    u32 lo = 0;
    u32 hi = 0;
    address lo_addr = unsafe_address(address_bits(address_of(lo)));
    proof_unsigned_bounds(proof, component, lo_addr, unsafe_address(address_bits(address_of(hi))));
    return unsafe_position<u32>(lo_addr);
}

bool source_length_field_matches(ValueProofSource source, usize component, address raw_key) on cpu {
    if (source.scalar_fields != address()) {
        if (scalar_at(source, component) != u32(BuiltinScalar::U32)) { return false; }
    }
    address cell = domain_row_at(source.proof, component);
    if (cell == address()) { return false; }
    return domain_tree_contains(cell, raw_key) != 0;
}

ValueProofSource read_value_source(address sources, usize index) on cpu {
    return unsafe_position<ValueProofSource>(slot_ptr(sources, index, size_of<ValueProofSource>()));
}

extern "C" u32 proof_resource_length_lower(address target, u32 initial, address sources, usize source_count) on cpu {
    IndexDomainKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    u32 bound = initial;
    if (unsafe_position<DomainKind>(target) == DomainKind::Fixed) {
        bound = unsafe_position<u32>(unsafe_address(address_bits(target) + 4u64));
    }
    if (index_resource_length_key(raw, target)) {
        usize s = 0u64;
        while (s < source_count) {
            ValueProofSource source = read_value_source(sources, s);
            usize component = 0u64;
            while (component < source.registers_count) {
                if (source_length_field_matches(source, component, raw)) {
                    bound = max(bound, proof_u32_minimum(source.proof, component));
                }
                component += 1u64;
            }
            s += 1u64;
        }
    }
    return bound;
}

u32 measure_scoped_u32_upper(address source_proof, usize component, address scope_facts, address scope_roots) on cpu {
    ProofRecord temp;
    address temp_addr = unsafe_address(address_bits(address_of(temp)));
    initialize_proof_record(temp_addr);
    ProofRecordColumns src = proof_record_columns(source_proof);
    ProofRecordColumns dst = proof_record_columns(temp_addr);

    if (component < unsafe_position<OrderedTree>(src.origins).count) {
        origin_rows_resize(dst.origins, 1u64);
        origin_rows_replace_field(dst.origins, 0u64, src.origins, component);
    }
    address cond = condition_field(src.conditions, component);
    if (cond != address()) {
        condition_slots_resize(dst.conditions, 1u64);
        clause_retain(cond);
        condition_slots_set(dst.conditions, 0u64, cond);
    }
    if (component < unsafe_position<ProofRangeColumn>(src.ranges).count) {
        proof_range_column_resize(dst.ranges, 1u64, false);
        proof_range_clone(proof_range_column_row(src.ranges, component), proof_range_column_row(dst.ranges, 0u64));
    }
    if (nonzero_flag_at(source_proof, component)) {
        proof_column_resize(dst.nonzero, ProofColumnKind::Nonzero, 1u64);
        unsafe_position<u8>(unsafe_position<ProofColumn>(dst.nonzero).rows) = u8(1);
    }
    address src_dom = domain_row_at(source_proof, component);
    if (src_dom != address()) {
        proof_column_resize(dst.domains, ProofColumnKind::Domains, 1u64);
        domain_tree_copy(src_dom, domain_row_at(temp_addr, 0u64));
    }

    if (scope_facts != address() && scope_roots != address()) {
        extend_proof_origins(scope_roots, dst.origins);
        u8 tag = u8(u32(BuiltinScalar::U32));
        impl_apply_scope_proof(ProofScalarRows(unsafe_address(address_bits(address_of(tag))), 0u64), 1u64, scope_facts, temp_addr);
    }
    u32 lo = 0;
    u32 hi = 0;
    address hi_addr = unsafe_address(address_bits(address_of(hi)));
    proof_unsigned_bounds(temp_addr, 0u64, unsafe_address(address_bits(address_of(lo))), hi_addr);
    u32 result = unsafe_position<u32>(hi_addr);

    origin_rows_clear(dst.origins);
    condition_slots_clear(dst.conditions);
    proof_range_column_clear(dst.ranges);
    proof_column_clear(dst.nonzero, ProofColumnKind::Nonzero);
    proof_column_clear(dst.domains, ProofColumnKind::Domains);
    return result;
}

extern "C" u32 proof_resource_length_upper(address target, u32 initial, address sources, usize source_count,
    address scope_facts, address scope_roots) on cpu {
    IndexDomainKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    u32 bound = initial;
    if (index_resource_length_key(raw, target)) {
        usize s = 0u64;
        while (s < source_count) {
            ValueProofSource source = read_value_source(sources, s);
            usize component = 0u64;
            while (component < source.registers_count) {
                if (source_length_field_matches(source, component, raw)) {
                    bound = min(bound, measure_scoped_u32_upper(source.proof, component, scope_facts, scope_roots));
                }
                component += 1u64;
            }
            s += 1u64;
        }
    }
    return bound;
}

IdentityRecords value_origins_for(ValueProofSource value, usize component, address fallback_id) on cpu {
    address origins_col = proof_record_columns(value.proof).origins;
    if (component < unsafe_position<OrderedTree>(origins_col).count) {
        OriginStorageView view = origin_storage_view(origin_row(origins_col, component));
        if (view.count > 0u64) {
            return IdentityRecords(view.records, view.count);
        }
    }
    if (value.registers != address() && component < value.registers_count) {
        usize reg = unsafe_position<usize>(slot_ptr(value.registers, component, size_of<usize>()));
        unsafe_position<IdentityKey>(fallback_id) = make_key_identity(NumericIdentity(IdentityKind::Register, reg, 0u64, 0u64));
        return IdentityRecords(fallback_id, 1u64);
    }
    return IdentityRecords(address(), 0u64);
}

IdentityRecords proof_origins_for(address proof, usize component) on cpu {
    address origins_col = proof_record_columns(proof).origins;
    if (component < unsafe_position<OrderedTree>(origins_col).count) {
        OriginStorageView view = origin_storage_view(origin_row(origins_col, component));
        return IdentityRecords(view.records, view.count);
    }
    return IdentityRecords(address(), 0u64);
}

address domains_or_empty(address proof, usize component, address empty_tree) on cpu {
    address row = domain_row_at(proof, component);
    return row != address() ? row : empty_tree;
}

extern "C" u32 proof_known_index_single(ValueProofSource value, usize component, address target, u32 limit,
    u32 has_upper, u64 upper, ValueProofSource length_value) on cpu {
    OrderedTree empty_dom = OrderedTree(address(), 0u64, 0u64, 0u64);
    address empty_ref = unsafe_address(address_bits(address_of(empty_dom)));
    address idx_doms = domains_or_empty(value.proof, component, empty_ref);
    if (domain_tree_contains(idx_doms, target) != 0) { return 1; }
    if (has_upper == 0 || upper < u64(limit)) { return 1; }
    IdentityKey idx_fb = make_key_identity(NumericIdentity(IdentityKind::Register, 0u64, 0u64, 0u64));
    IdentityKey len_fb = make_key_identity(NumericIdentity(IdentityKind::Register, 0u64, 0u64, 0u64));
    IdentityRecords idx_orig = value_origins_for(value, component, unsafe_address(address_bits(address_of(idx_fb))));
    IdentityRecords len_orig = value_origins_for(length_value, 0u64, unsafe_address(address_bits(address_of(len_fb))));
    address len_doms = domains_or_empty(length_value.proof, 0u64, empty_ref);
    return impl_proof_length_relation(idx_orig, idx_doms, len_orig, len_doms, 1);
}

extern "C" u32 proof_index_in_fast(ValueProofSource value, address target, u32 minimum, address selected_length,
    address sources, usize source_count, address same_ctx, cfn<u32, address, usize, usize> same_length,
    address out_limit) on cpu requires nonzero(same_length) {
    IndexDomainKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    bool has_key = index_resource_length_key(raw, target);
    u32 limit = minimum;
    if (unsafe_position<DomainKind>(target) == DomainKind::Fixed) {
        limit = unsafe_position<u32>(unsafe_address(address_bits(target) + 4u64));
    }
    if (has_key) {
        usize s = 0u64;
        while (s < source_count) {
            ValueProofSource source = read_value_source(sources, s);
            usize component = 0u64;
            while (component < source.registers_count) {
                if (source_length_field_matches(source, component, raw)) {
                    limit = max(limit, proof_u32_minimum(source.proof, component));
                }
                component += 1u64;
            }
            s += 1u64;
        }
    }
    if (selected_length != address()) {
        limit = max(limit, proof_u32_minimum(selected_length, 0u64));
    }
    unsafe_position<u32>(out_limit) = limit;

    OrderedTree empty_dom = OrderedTree(address(), 0u64, 0u64, 0u64);
    address empty_ref = unsafe_address(address_bits(address_of(empty_dom)));
    address idx_doms = domains_or_empty(value.proof, 0u64, empty_ref);
    if (domain_tree_contains(idx_doms, target) != 0) { return 1; }
    if (unsafe_position<DomainKind>(target) == DomainKind::Data) {
        let binding = unsafe_position<usize>(unsafe_address(address_bits(target) + 8u64));
        FactCursor cursor = domain_tree_cursor(idx_doms);
        while (true) {
            let entry = domain_tree_next(idx_doms, address_of(cursor), 0);
            if (entry == address()) { break; }
            if (unsafe_position<DomainKind>(entry) == DomainKind::Data) {
                let other = unsafe_position<usize>(unsafe_address(address_bits(entry) + 8u64));
                if (same_length(same_ctx, binding, other) != 0) { return 1; }
            }
        }
    }

    ProofRangeStorage ranges = empty_range_storage();
    address ranges_addr = unsafe_address(address_bits(address_of(ranges)));
    proof_value_component_ranges(value, 0u64, false, ranges_addr);
    ProofRangeSpan sp = proof_range_span(ranges_addr);
    bool within_limit = sp.count == 0u64
        || proof_range_record(sp.rows, sp.count - 1u64).upper < u64(limit);
    proof_range_drop(ranges_addr);
    if (within_limit) { return 1; }

    IdentityKey idx_fb = make_key_identity(NumericIdentity(IdentityKind::Register, 0u64, 0u64, 0u64));
    IdentityRecords idx_orig = value_origins_for(value, 0u64, unsafe_address(address_bits(address_of(idx_fb))));
    if (has_key) {
        usize s = 0u64;
        while (s < source_count) {
            ValueProofSource source = read_value_source(sources, s);
            usize component = 0u64;
            while (component < source.registers_count) {
                if (source_length_field_matches(source, component, raw)) {
                    IdentityRecords len_orig = proof_origins_for(source.proof, component);
                    address len_doms = domains_or_empty(source.proof, component, empty_ref);
                    if (impl_proof_length_relation(idx_orig, idx_doms, len_orig, len_doms, 1) != 0) {
                        return 1;
                    }
                }
                component += 1u64;
            }
            s += 1u64;
        }
    }
    if (selected_length != address()) {
        IdentityRecords len_orig = proof_origins_for(selected_length, 0u64);
        address len_doms = domains_or_empty(selected_length, 0u64, empty_ref);
        if (impl_proof_length_relation(idx_orig, idx_doms, len_orig, len_doms, 1) != 0) {
            return 1;
        }
    }
    return 0;
}

address conjoin_scoped_path(address left, address right) on cpu {
    let combined = combine_clause_both(left, right);
    clause_release(left);
    clause_release(right);
    return combined;
}

void add_scoped_fact(address facts, FactView view) on cpu {
    FactKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    materialize_fact(view, raw);
    fact_tree_insert(facts, raw);
}

address conjoin_component_cond(address known, address proof, usize component) on cpu {
    address payload = condition_field(proof_record_columns(proof).conditions, component);
    if (payload == address()) { return known; }
    ProofConditionCases cases = borrowed_condition_cases(payload);
    return conjoin_scoped_path(known, combine_clause_either(cases.no, cases.yes));
}

address add_scoped_length_slot(address known, address violations, address identity, address unsigned32,
    address proof, usize component) on cpu {
    address updated = conjoin_component_cond(known, proof, component);
    OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
    ProofRecordColumns rec = proof_record_columns(proof);
    ProofFactFields pf = proof_fact_fields(rec, component);
    proof_facts(address_of(facts), ProofFactsInput(unsigned32, address(), pf.origins, pf.ranges, pf.domains,
        address(), ProofFactCases(address(), address()), 0u64, ProofFactsMode::Proof, pf.nonzero, 0, 0));
    updated = conjoin_scoped_path(updated, checked_clause_facts(address_of(facts)));
    address origins_col = rec.origins;
    OriginStorageView rows = origin_storage_view(origins_col);
    if (component < rows.count) {
        address row = origin_row(origins_col, component);
        OriginStorageView list = origin_storage_view(row);
        usize origin = 0u64;
        while (origin < list.count) {
            let len_id = origin_list_get(row, origin);
            add_scoped_fact(violations, FactView(1, FactKind::Below, len_id, identity,
                address(), unsigned32, 0u64, 0u64, 0, 0));
            origin += 1u64;
        }
    }
    return updated;
}

extern "C" u32 proof_index_in_scoped(address path, address environment, address identity, address target,
    u32 limit, address value_proof, address selected_length, address sources, usize source_count) on cpu {
    let available = checked_clause_facts(environment);
    address known = combine_clause_both(path, available);
    clause_release(available);
    known = conjoin_component_cond(known, value_proof, 0u64);

    OrderedTree outside = OrderedTree(address(), 0u64, 0u64, 0u64);
    let violations = unsafe_address(address_bits(address_of(outside)));
    let scalar = u8(u32(BuiltinScalar::U32));
    let unsigned32 = unsafe_address(address_bits(address_of(scalar)));
    add_scoped_fact(violations, FactView(1, FactKind::Outside, identity, address(),
        target, address(), 0u64, 0u64, 0, 0));
    add_scoped_fact(violations, fact_bound(identity, unsigned32, u64(limit), 1));

    IndexDomainKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    if (index_resource_length_key(raw, target)) {
        usize s = 0u64;
        while (s < source_count) {
            ValueProofSource source = read_value_source(sources, s);
            usize component = 0u64;
            while (component < source.registers_count) {
                if (source_length_field_matches(source, component, raw)) {
                    known = add_scoped_length_slot(known, violations, identity, unsigned32, source.proof, component);
                }
                component += 1u64;
            }
            s += 1u64;
        }
    }
    if (selected_length != address()) {
        known = add_scoped_length_slot(known, violations, identity, unsigned32, selected_length, 0u64);
    }

    address rejected = checked_clause_facts(violations);
    let hit = overlap(unsafe_address(address_bits(address_of(known))),
        unsafe_address(address_bits(address_of(rejected))), 1);
    clause_release(rejected);
    clause_release(known);
    return u32(hit == 0);
}
