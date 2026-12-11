module bootstrap.proof_integer_ops;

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
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.float_ranges;
import bootstrap.integer_ranges;
import bootstrap.value_proof_capture;
import bootstrap.predicate_cases_types;
import bootstrap.predicate_cases_domains;
import bootstrap.float_proofs;
import bootstrap.prefix_facts;

struct DomainBoundKey {
    DomainKind kind;
    u32 reserved;
    IdentityKey identity;
    u32 distance;
};

address offset_ptr(address base, u64 bytes) on cpu {
    return unsafe_address(address_bits(base) + bytes);
}

address slot_ptr(address base, usize index, usize stride) on cpu {
    return offset_ptr(base, u64(index) * u64(stride));
}

u8 scalar_u8_at(ValueProofSource value, usize component) on cpu {
    return unsafe_position<u8>(slot_ptr(value.scalar_fields, component, value.scalar_stride));
}

u32 scalar_at(ValueProofSource value, usize component) on cpu {
    return u32(scalar_u8_at(value, component));
}

address domain_row_at(address proof, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn col = unsafe_position<ProofColumn>(cols.domains);
    if (component >= col.count) { return address(); }
    return slot_ptr(col.rows, component, size_of<OrderedTree>());
}

bool nonzero_flag_at(address proof, usize component) on cpu {
    ProofRecordColumns cols = proof_record_columns(proof);
    ProofColumn col = unsafe_position<ProofColumn>(cols.nonzero);
    if (component >= col.count) { return false; }
    return unsafe_position<u8>(slot_ptr(col.rows, component, size_of<u8>())) != u8(0);
}

RangeRecords proof_interval_records(address ranges_col, usize component, address full_range) on cpu {
    ProofRangeColumn col = unsafe_position<ProofRangeColumn>(ranges_col);
    if (component >= col.count) {
        return RangeRecords(full_range, 1u64);
    }
    address st = proof_range_column_row(ranges_col, component);
    return RangeRecords(proof_range_records(st), unsafe_position<ProofRangeStorage>(st).count);
}

ProofComponentInput value_component_input(ValueProofSource value, usize component, address full_range) on cpu {
    ProofRecordColumns cols = proof_record_columns(value.proof);
    RangeRecords rr = proof_interval_records(cols.ranges, component, full_range);
    u32 is_const = value.constants == address() ? 0 : 1;
    u64 bits = is_const != 0 ? unsafe_position<u64>(slot_ptr(value.constants, component, size_of<u64>())) : 0u64;
    return ProofComponentInput(rr.records, rr.count, bits, is_const);
}

RangeRecords storage_as_records(address storage) on cpu {
    return RangeRecords(proof_range_records(storage), unsafe_position<ProofRangeStorage>(storage).count);
}

ProofRangeStorage empty_range_storage() on cpu {
    return ProofRangeStorage(0u64, BitRange(0u64, 0u64));
}

IdentityKey register_identity(ValueProofSource value, usize component) on cpu {
    usize reg = unsafe_position<usize>(slot_ptr(value.registers, component, size_of<usize>()));
    return make_key_identity(NumericIdentity(IdentityKind::Register, u64(reg), 0u64, 0u64));
}

IdentityRecords component_origin_records(ValueProofSource value, usize component, address fallback) on cpu {
    ProofRecordColumns cols = proof_record_columns(value.proof);
    OriginStorageView rows = origin_storage_view(cols.origins);
    if (component < rows.count) {
        OriginStorageView row_view = origin_storage_view(origin_row(cols.origins, component));
        if (row_view.count != 0u64) {
            return IdentityRecords(row_view.records, row_view.count);
        }
    }
    unsafe_position<IdentityKey>(fallback) = register_identity(value, component);
    return IdentityRecords(fallback, 1u64);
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

OperandKey value_operand(ValueProofSource value, usize component) on cpu {
    if (value.constants != address()) {
        u64 bits = unsafe_position<u64>(slot_ptr(value.constants, component, size_of<u64>()));
        return constant_operand_key(scalar_u8_at(value, component), bits);
    }
    IdentityKey id = value_component_identity(value, component);
    return value_operand_key(unsafe_address(address_bits(address_of(id))));
}

bool value_component_nonzero(ValueProofSource value, usize component, address full_addr) on cpu {
    u8 s_u8 = scalar_u8_at(value, component);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(s_u8))));
    if (fsv.kind != 0 && fsv.kind != 1) { return false; }
    if (nonzero_flag_at(value.proof, component)) { return true; }
    if (value.constants != address()) {
        if (unsafe_position<u64>(slot_ptr(value.constants, component, size_of<u64>())) != 0u64) { return true; }
    }
    ProofRecordColumns cols = proof_record_columns(value.proof);
    RangeRecords rr = proof_interval_records(cols.ranges, component, full_addr);
    return !range_set_contains(rr, fsv.bias);
}

extern "C" bool proof_same_component(
    ValueProofSource left,
    usize left_index,
    ValueProofSource right,
    usize right_index
) on cpu {
    IdentityKey left_fb;
    IdentityKey right_fb;
    IdentityRecords l_rec = component_origin_records(left, left_index, unsafe_address(address_bits(address_of(left_fb))));
    IdentityRecords r_rec = component_origin_records(right, right_index, unsafe_address(address_bits(address_of(right_fb))));
    return same_origin(l_rec, r_rec);
}

extern "C" bool proof_component_nonzero(ValueProofSource value, usize component) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    return value_component_nonzero(value, component, unsafe_address(address_bits(address_of(full))));
}

bool evidence_zero_quotient(u32 scalar, ValueProofSource left, usize ai, ValueProofSource right, usize bi) on cpu {
    address doms = domain_row_at(left.proof, ai);
    if (doms == address()) { return false; }
    OperandKey divisor = value_operand(right, bi);
    address div_addr = unsafe_address(address_bits(address_of(divisor)));
    FactCursor cursor = domain_tree_cursor(doms);
    address cur_addr = unsafe_address(address_bits(address_of(cursor)));
    while (true) {
        address entry = domain_tree_next(doms, cur_addr, 0);
        if (entry == address()) { return false; }
        if (unsafe_position<DomainKind>(entry) == DomainKind::Computed) {
            ComputedDomainView view = inspect_computed_domain(entry);
            if (view.is_selection == 0 && view.operation == u8(4) && u32(view.scalar) == scalar) {
                if (order_operand(view.right, div_addr) == 0) { return true; }
            }
        }
    }
}

u32 evidence_minimum_difference(ValueProofSource left, usize ai, ValueProofSource right, usize bi) on cpu {
    IdentityKey left_fb;
    IdentityKey right_fb;
    IdentityRecords l_orig = component_origin_records(left, ai, unsafe_address(address_bits(address_of(left_fb))));
    IdentityRecords r_orig = component_origin_records(right, bi, unsafe_address(address_bits(address_of(right_fb))));
    u32 best = 0;
    address l_doms = domain_row_at(left.proof, ai);
    if (l_doms != address()) {
        FactCursor cursor = domain_tree_cursor(l_doms);
        address cur_addr = unsafe_address(address_bits(address_of(cursor)));
        while (true) {
            address entry = domain_tree_next(l_doms, cur_addr, 0);
            if (entry == address()) { break; }
            DomainBoundKey bound = unsafe_position<DomainBoundKey>(entry);
            if (bound.kind == DomainKind::Lower || bound.kind == DomainKind::Offset) {
                if (origins_contain(r_orig, unsafe_address(address_bits(address_of(bound.identity))))) {
                    if (bound.distance > best) { best = bound.distance; }
                }
            }
        }
    }
    address r_doms = domain_row_at(right.proof, bi);
    if (r_doms != address()) {
        FactCursor cursor = domain_tree_cursor(r_doms);
        address cur_addr = unsafe_address(address_bits(address_of(cursor)));
        while (true) {
            address entry = domain_tree_next(r_doms, cur_addr, 0);
            if (entry == address()) { break; }
            InternalUpper up = inspect_fact_upper(entry);
            if (up.present != 0 && origins_contain(l_orig, up.identity)) {
                if (up.distance > best) { best = up.distance; }
            }
        }
    }
    return best;
}

void build_binary_ranges(
    u32 op_code,
    address op_ptr,
    usize op_len,
    u32 scalar,
    bool is_signed,
    ValueProofSource left,
    ValueProofSource right,
    usize count,
    address out_ranges,
    address origins_out,
    address full_addr
) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    proof_range_column_reserve(out_ranges, count);
    bool check_same = op_code == 1 || (op_code >= 3 && op_code <= 7) || op_code == 10 || op_code == 11;
    bool check_zq = op_code == 3 && !is_signed;
    bool check_md = op_code == 1 && !is_signed;
    usize i = 0u64;
    while (i < count) {
        usize ai = i % left.registers_count;
        usize bi = i % right.registers_count;
        bool same_v = check_same && proof_same_component(left, ai, right, bi);
        bool zq = check_zq && evidence_zero_quotient(scalar, left, ai, right, bi);
        u32 md = (check_md && !same_v) ? evidence_minimum_difference(left, ai, right, bi) : 0;

        ProofRangeStorage a_st = empty_range_storage();
        address a_addr = unsafe_address(address_bits(address_of(a_st)));
        proof_component_ranges(scalar_at(left, ai), value_component_input(left, ai, full_addr),
            nonzero_flag_at(left.proof, ai), false, a_addr);

        ProofRangeStorage b_st = empty_range_storage();
        address b_addr = unsafe_address(address_bits(address_of(b_st)));
        proof_component_ranges(scalar_at(right, bi), value_component_input(right, bi, full_addr),
            nonzero_flag_at(right.proof, bi), false, b_addr);

        BinaryRangeInputs flags = BinaryRangeInputs(
            scalar, scalar_at(right, bi), same_v ? 1 : 0, zq ? 1 : 0, md, 1
        );
        ProofRangeStorage r_st = empty_range_storage();
        address r_addr = unsafe_address(address_bits(address_of(r_st)));
        u32 orig = proof_range_binary(op_ptr, u64(op_len), storage_as_records(a_addr), storage_as_records(b_addr), flags, r_addr);

        proof_range_drop(a_addr);
        proof_range_drop(b_addr);
        proof_range_column_push(out_ranges, r_addr);
        unsafe_position<u8>(slot_ptr(origins_out, i, size_of<u8>())) = u8(orig);
        i += 1u64;
    }
}

void build_or_nonzero(ValueProofSource left, ValueProofSource right, usize count, address out_nonzero, address full_addr) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    proof_column_reserve(out_nonzero, count, size_of<u8>());
    usize k = 0u64;
    while (k < count) {
        bool nz = value_component_nonzero(left, k % left.registers_count, full_addr)
            || value_component_nonzero(right, k % right.registers_count, full_addr);
        u8 flag = nz ? u8(1) : u8(0);
        proof_column_push(out_nonzero, unsafe_address(address_bits(address_of(flag))), size_of<u8>());
        k += 1u64;
    }
}

void build_u32_arithmetic_domains(u32 op_code, ValueProofSource left, ValueProofSource right, usize count, address out_domains, address full_addr) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    address rows = proof_column_resize(out_domains, ProofColumnKind::Domains, count);
    usize i = 0u64;
    while (i < count) {
        usize ai = i % left.registers_count;
        usize bi = i % right.registers_count;
        IdentityKey l_id = value_component_identity(left, ai);
        IdentityKey r_id = value_component_identity(right, bi);
        IdentityKey l_fb;
        IdentityKey r_fb;
        IdentityRecords l_orig = component_origin_records(left, ai, unsafe_address(address_bits(address_of(l_fb))));
        IdentityRecords r_orig = component_origin_records(right, bi, unsafe_address(address_bits(address_of(r_fb))));
        ArithmeticIndexSide l_side = ArithmeticIndexSide(
            domain_row_at(left.proof, ai),
            unsafe_address(address_bits(address_of(l_id))),
            l_orig,
            value_component_input(left, ai, full_addr),
            scalar_at(left, ai),
            nonzero_flag_at(left.proof, ai) ? 1 : 0
        );
        ArithmeticIndexSide r_side = ArithmeticIndexSide(
            domain_row_at(right.proof, bi),
            unsafe_address(address_bits(address_of(r_id))),
            r_orig,
            value_component_input(right, bi, full_addr),
            scalar_at(right, bi),
            nonzero_flag_at(right.proof, bi) ? 1 : 0
        );
        impl_arithmetic_index_domains(l_side, r_side, slot_ptr(rows, i, size_of<OrderedTree>()), op_code);
        i += 1u64;
    }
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

void apply_shift_known_bits(ValueProofSource left, ValueProofSource right, u32 scalar, u32 is_left, usize count, address output, address full_addr) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    u8 scalar_u8 = u8(scalar);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(scalar_u8))));
    usize component = 0u64;
    while (component < count) {
        usize ai = component % left.registers_count;
        usize bi = component % right.registers_count;
        ProofRangeStorage a_tmp = empty_range_storage();
        address a_tmp_addr = unsafe_address(address_bits(address_of(a_tmp)));
        proof_component_ranges(scalar, value_component_input(left, ai, full_addr), nonzero_flag_at(left.proof, ai), true, a_tmp_addr);
        RangeRecords a_rr = storage_as_records(a_tmp_addr);
        BitPattern src_bits = known_proof(fsv.mask, fsv.bias, a_rr.records, a_rr.count, c_function(proof_range_record), domain_row_at(left.proof, ai));
        proof_range_drop(a_tmp_addr);

        ProofRangeStorage b_ranges = empty_range_storage();
        address b_addr = unsafe_address(address_bits(address_of(b_ranges)));
        proof_component_ranges(scalar_at(right, bi), value_component_input(right, bi, full_addr), nonzero_flag_at(right.proof, bi), false, b_addr);
        ProofRangeStorage cnts = empty_range_storage();
        address cnts_addr = unsafe_address(address_bits(address_of(cnts)));
        range_set_counts(storage_as_records(b_addr), cnts_addr, scalar);
        RangeRecords cnts_rr = storage_as_records(cnts_addr);
        BitPattern shifted = known_shifted(fsv.mask, fsv.bias, is_left, src_bits, cnts_rr.records, cnts_rr.count, c_function(proof_range_record));
        proof_range_drop(b_addr);
        proof_range_drop(cnts_addr);
        if (shifted.mask != 0u64) {
            IndexDomainKey dk;
            address dk_addr = unsafe_address(address_bits(address_of(dk)));
            write_scope_known_bits(dk_addr, scalar_u8, shifted.mask, shifted.value);
            mark_proof_domain(output, component, dk_addr);
        }
        component += 1u64;
    }
}

u32 parse_integer_op(address op_ptr, usize op_len) on cpu {
    if (op_ptr == address()) { return 12; }
    if (op_len == 1u64) {
        u8 b = unsafe_position<u8>(op_ptr);
        if (b == u8(43)) { return 0; }
        if (b == u8(45)) { return 1; }
        if (b == u8(42)) { return 2; }
        if (b == u8(47)) { return 3; }
        if (b == u8(37)) { return 4; }
        if (b == u8(38)) { return 5; }
        if (b == u8(124)) { return 6; }
        if (b == u8(94)) { return 7; }
    } else if (op_len == 2u64) {
        u8 b0 = unsafe_position<u8>(op_ptr);
        u8 b1 = unsafe_position<u8>(offset_ptr(op_ptr, 1u64));
        if (b0 == u8(60) && b1 == u8(60)) { return 8; }
        if (b0 == u8(62) && b1 == u8(62)) { return 9; }
    } else if (op_len == 3u64) {
        u8 b0 = unsafe_position<u8>(op_ptr);
        u8 b1 = unsafe_position<u8>(offset_ptr(op_ptr, 1u64));
        u8 b2 = unsafe_position<u8>(offset_ptr(op_ptr, 2u64));
        if (b0 == u8(109) && b1 == u8(105) && b2 == u8(110)) { return 10; }
        if (b0 == u8(109) && b1 == u8(97) && b2 == u8(120)) { return 11; }
    }
    return 12;
}

extern "C" void proof_integer_arithmetic(
    address op_ptr,
    usize op_len,
    ValueProofSource left,
    ValueProofSource right,
    usize count,
    address origins_out,
    address output
) on cpu {
    initialize_proof_record(output);
    if (left.registers_count == 0u64 || right.registers_count == 0u64 || count == 0u64) { return; }
    u32 op_code = parse_integer_op(op_ptr, op_len);
    u32 scalar = scalar_at(left, 0u64);
    ScalarEncoding enc = scalar_encoding(scalar);
    bool is_signed = enc.kind == ScalarKind::Signed;
    if (enc.kind != ScalarKind::Unsigned && !is_signed) { return; }

    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns out_cols = proof_record_columns(output);

    build_binary_ranges(op_code, op_ptr, op_len, scalar, is_signed, left, right, count, out_cols.ranges, origins_out, full_addr);
    if (op_code == 6) {
        build_or_nonzero(left, right, count, out_cols.nonzero, full_addr);
    }
    if (scalar == u32(BuiltinScalar::U32)) {
        build_u32_arithmetic_domains(op_code, left, right, count, out_cols.domains, full_addr);
    }
    if (op_code == 8 || op_code == 9) {
        apply_shift_known_bits(left, right, scalar, op_code == 8 ? 1 : 0, count, output, full_addr);
    }
}

void tile_sum_integer_slot(
    address input,
    usize component,
    u32 scalar,
    u32 minimum,
    u32 maximum,
    u32 has_nonzero,
    u32 nonzero,
    address output
) on cpu {
    unsafe_position<ProofRangeStorage>(output) = empty_range_storage();
    ScalarEncoding enc = scalar_encoding(scalar);
    bool is_signed = enc.kind == ScalarKind::Signed;
    if (enc.kind != ScalarKind::Unsigned && !is_signed) {
        range_set_full(output);
        return;
    }
    u8 s_u8 = u8(scalar);
    BitRange hull = proof_element_hull(input, component, unsafe_address(address_bits(address_of(s_u8))));
    if (hull.lower > hull.upper) { return; }
    IntegerRangePieces pieces = integer_range_tile_sum(
        enc.width, is_signed ? 1 : 0, hull, TileSumLanes(minimum, maximum, has_nonzero, nonzero)
    );
    if (pieces.count >= 1) { proof_range_push(output, pieces.first); }
    if (pieces.count >= 2) { proof_range_push(output, pieces.second); }
    proof_range_finish(output, unsafe_position<ProofRangeStorage>(output).count);
}

bool float_bits_is_nan(u32 width, u64 bits) on cpu {
    if (width == 32) {
        u32 v = u32(bits);
        return (v & 2139095040) == 2139095040 && (v & 8388607) != 0;
    }
    return (bits & 9218868437227405312u64) == 9218868437227405312u64 && (bits & 4503599627370495u64) != 0u64;
}

bool float_bits_is_zero(u32 width, u64 bits) on cpu {
    if (width == 32) {
        return (u32(bits) & 2147483647) == 0;
    }
    return (bits & 9223372036854775807u64) == 0u64;
}

extern "C" u32 proof_numeric_intervals(
    u32 scalar,
    address pairs,
    usize count,
    address output
) on cpu {
    unsafe_position<ProofRangeStorage>(output) = empty_range_storage();
    ScalarEncoding enc = scalar_encoding(scalar);
    bool is_float = enc.kind == ScalarKind::Float;
    u8 s_u8 = u8(scalar);
    u64 bias = is_float ? 0u64 : inspect_fact_scalar(unsafe_address(address_bits(address_of(s_u8)))).bias;
    u64 neg_zero = enc.width == 32 ? 2147483648u64 : 9223372036854775808u64;

    usize i = 0u64;
    while (i < count) {
        BitRange item = unsafe_position<BitRange>(slot_ptr(pairs, i, size_of<BitRange>()));
        u64 lo = item.lower;
        u64 hi = item.upper;
        if (is_float) {
            if (float_bits_is_nan(enc.width, lo) || float_bits_is_nan(enc.width, hi)) {
                proof_range_drop(output);
                return 1;
            }
            if (float_bits_is_zero(enc.width, lo)) { lo = neg_zero; }
            if (float_bits_is_zero(enc.width, hi)) { hi = 0u64; }
            lo = float_order(enc.width, lo);
            hi = float_order(enc.width, hi);
        } else {
            lo = lo ^ bias;
            hi = hi ^ bias;
        }
        if (lo > hi) {
            proof_range_drop(output);
            return 2;
        }
        proof_range_push(output, BitRange(lo, hi));
        i += 1u64;
    }
    proof_range_finish(output, unsafe_position<ProofRangeStorage>(output).count);
    return 0;
}

extern "C" void proof_tile_sum(
    address input,
    address length_proof,
    address scalar_fields,
    usize scalar_stride,
    usize width,
    address nonzero_ctx,
    cfn<TileNonzeroOption, address, usize, u32> nonzero_fn,
    address output
) on cpu requires nonzero(nonzero_fn) {
    initialize_proof_record(output);
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns len_cols = proof_record_columns(length_proof);
    RangeRecords len_rr = proof_interval_records(len_cols.ranges, 0u64, full_addr);
    BitRange bounds = proof_range_projected_hull(len_rr, RangeSetProjection(1u64, 4294967295u64, 0u64, 0));

    ProofRecordColumns out_cols = proof_record_columns(output);
    proof_range_column_reserve(out_cols.ranges, width);

    usize component = 0u64;
    while (component < width) {
        ProofRangeStorage st = empty_range_storage();
        address st_addr = unsafe_address(address_bits(address_of(st)));
        if (bounds.lower <= bounds.upper) {
            u32 scalar = u32(unsafe_position<u8>(slot_ptr(scalar_fields, component, scalar_stride)));
            if (scalar == u32(BuiltinScalar::F32) || scalar == u32(BuiltinScalar::F64)) {
                ProofRecordColumns in_cols = proof_record_columns(input);
                RangeRecords in_rr = proof_interval_records(in_cols.ranges, component, full_addr);
                FloatRange fr = float_sum_range(scalar, ProofComponentInput(in_rr.records, in_rr.count, 0u64, 0), bounds.upper);
                if (fr.state == 1) {
                    range_set_interval(st_addr, fr.lower, fr.upper);
                } else if (fr.state != 2) {
                    range_set_full(st_addr);
                }
            } else {
                TileNonzeroOption nz = scalar != u32(BuiltinScalar::Bool)
                    ? nonzero_fn(nonzero_ctx, component, u32(bounds.upper))
                    : TileNonzeroOption(0, 0);
                tile_sum_integer_slot(input, component, scalar, u32(bounds.lower), u32(bounds.upper),
                    nz.present, nz.value, st_addr);
            }
        }
        proof_range_column_push(out_cols.ranges, st_addr);
        component += 1u64;
    }
}
