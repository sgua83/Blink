module bootstrap.proof_arithmetic;

import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.scalar_values;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.proof_columns;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.clause_storage;
import bootstrap.value_conditions;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.float_ranges;
import bootstrap.float_proofs;
import bootstrap.value_proof_capture;
import bootstrap.integer_ranges;
import bootstrap.proof_origins;
import bootstrap.proof_projection;
import bootstrap.proof_sources;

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

ProofComponentInput proof_component_input(address ranges_col, usize component, address full_range) on cpu {
    RangeRecords rr = proof_interval_records(ranges_col, component, full_range);
    return ProofComponentInput(rr.records, rr.count, 0u64, 0);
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

ProofRangeStorage decode_float_range(FloatRange value) on cpu {
    ProofRangeStorage out = empty_range_storage();
    address out_addr = unsafe_address(address_bits(address_of(out)));
    if (value.state == 1) {
        range_set_interval(out_addr, value.lower, value.upper);
    } else if (value.state != 2) {
        range_set_full(out_addr);
    }
    return out;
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

extern "C" void proof_math(
    u32 op,
    ValueProofSource left,
    u32 has_right,
    ValueProofSource right,
    address output
) on cpu {
    initialize_proof_record(output);
    if (left.registers_count == 0u64) { return; }
    bool use_right = has_right != 0 && right.registers_count != 0u64;
    usize width = left.registers_count;
    if (use_right && right.registers_count > width) { width = right.registers_count; }
    u32 scalar = scalar_at(left, 0u64);
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofComponentInput empty_in = ProofComponentInput(address(), 0u64, 0u64, 0);
    ProofRecordColumns out_cols = proof_record_columns(output);
    proof_range_column_reserve(out_cols.ranges, width);
    usize i = 0u64;
    while (i < width) {
        ProofComponentInput l_in = value_component_input(left, i % left.registers_count, full_addr);
        ProofComponentInput r_in = empty_in;
        if (use_right && right.registers_count != 0u64) {
            r_in = value_component_input(right, i % right.registers_count, full_addr);
        }
        FloatRange fr = float_math(BuiltinMath(op), scalar, l_in, r_in);
        ProofRangeStorage st = decode_float_range(fr);
        proof_range_column_push(out_cols.ranges, unsafe_address(address_bits(address_of(st))));
        i += 1u64;
    }
}

extern "C" void proof_unary(
    u32 op,
    ValueProofSource value,
    address output
) on cpu {
    initialize_proof_record(output);
    ProofRecordColumns out_cols = proof_record_columns(output);
    if (op == 3) {
        ProjectionCases cases = capture_value_cases(value, 0u64);
        address cond = clause_pair(StoredClauseKind::Condition, 0, cases.yes, cases.no);
        condition_slots_push(out_cols.conditions, cond);
        return;
    }
    usize width = value.registers_count;
    if (width == 0u64) { return; }
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    if (op == 0) {
        proof_range_column_reserve(out_cols.ranges, width);
        usize i = 0u64;
        while (i < width) {
            FloatRange fr = float_negate(scalar_at(value, i), value_component_input(value, i, full_addr));
            ProofRangeStorage st = decode_float_range(fr);
            proof_range_column_push(out_cols.ranges, unsafe_address(address_bits(address_of(st))));
            i += 1u64;
        }
        return;
    }
    u32 s0 = scalar_at(value, 0u64);
    ScalarEncoding enc = scalar_encoding(s0);
    if (enc.kind == ScalarKind::Unsigned || enc.kind == ScalarKind::Signed) {
        bool has_op = op == 4 || op == 1 || op == 2;
        IntegerRangeUnary uop = op == 4 ? IntegerRangeUnary::BitNot : IntegerRangeUnary::Negate;
        u32 signed = enc.kind == ScalarKind::Signed ? 1 : 0;
        proof_range_column_reserve(out_cols.ranges, width);
        usize i = 0u64;
        while (i < width) {
            ProofRangeStorage src = empty_range_storage();
            address src_addr = unsafe_address(address_bits(address_of(src)));
            proof_component_ranges(
                scalar_at(value, i),
                value_component_input(value, i, full_addr),
                nonzero_flag_at(value.proof, i),
                false,
                src_addr
            );
            ProofRangeStorage dst = empty_range_storage();
            address dst_addr = unsafe_address(address_bits(address_of(dst)));
            if (!has_op) {
                if (src.count != 0u64) { range_set_full(dst_addr); }
            } else {
                address recs = proof_range_records(src_addr);
                u64 j = 0u64;
                while (j < src.count) {
                    BitRange item = proof_range_record(recs, j);
                    IntegerRangePieces pieces = integer_range_unary(uop, enc.width, signed, item);
                    if (pieces.count >= 1) { proof_range_push(dst_addr, pieces.first); }
                    if (pieces.count >= 2) { proof_range_push(dst_addr, pieces.second); }
                    j += 1u64;
                }
                proof_range_finish(dst_addr, dst.count);
            }
            proof_range_drop(src_addr);
            proof_range_column_push(out_cols.ranges, dst_addr);
            i += 1u64;
        }
    }
}

extern "C" void proof_texture_sample(
    u32 has_format,
    u32 format,
    ValueProofSource coordinate,
    ValueProofSource lod,
    address output
) on cpu {
    initialize_proof_record(output);
    if (has_format == 0) { return; }
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofComponentInput empty_in = ProofComponentInput(address(), 0u64, 0u64, 0);
    u32 has_z = coordinate.registers_count == 3u64 ? 1 : 0;
    TextureSampleInput input = TextureSampleInput(
        value_component_input(coordinate, 0u64, full_addr),
        value_component_input(coordinate, 1u64, full_addr),
        has_z != 0 ? value_component_input(coordinate, 2u64, full_addr) : empty_in,
        value_component_input(lod, 0u64, full_addr),
        has_z
    );
    FloatRange fr = texture_sample_range(TexelFormat(format), input);
    if (fr.state == 1) {
        ProofRangeStorage st = decode_float_range(fr);
        address st_addr = unsafe_address(address_bits(address_of(st)));
        ProofRecordColumns out_cols = proof_record_columns(output);
        proof_range_column_repeat(out_cols.ranges, st_addr, 4u64);
        proof_range_drop(st_addr);
    }
}

extern "C" bool proof_float_preserve_value(ValueProofSource value, usize component) on cpu {
    if (value.registers_count == 0u64) { return false; }
    usize c = component % value.registers_count;
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    return float_ranges_require_preserve(
        scalar_at(value, c),
        value_component_input(value, c, full_addr),
        domain_row_at(value.proof, c)
    );
}

extern "C" bool proof_float_preserve_result(address proof, u32 scalar, usize component) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns cols = proof_record_columns(proof);
    return float_ranges_require_preserve(
        scalar,
        proof_component_input(cols.ranges, component, full_addr),
        domain_row_at(proof, component)
    );
}

extern "C" void proof_written_integer_bits(
    address proof,
    usize component,
    u32 scalar,
    u64 mask,
    u64 kept,
    u64 ordered,
    address output
) on cpu {
    initialize_proof_record(output);
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns cols = proof_record_columns(proof);
    RangeRecords src = proof_interval_records(cols.ranges, component, full_addr);
    u8 s_u8 = u8(scalar);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(s_u8))));

    ProofRangeStorage restricted = empty_range_storage();
    address rest_addr = unsafe_address(address_bits(address_of(restricted)));
    range_set_restrict(src, rest_addr, 0u64, fsv.mask);

    BitRange ord_item = BitRange(ordered, ordered);
    RangeRecords ord_rr = RangeRecords(unsafe_address(address_bits(address_of(ord_item))), 1u64);
    u8 and_ch = u8(38);
    u8 or_ch = u8(124);
    BinaryRangeInputs flags = BinaryRangeInputs(scalar, scalar, 0, 0, 0, 0);

    ProofRangeStorage range_st = empty_range_storage();
    address range_addr = unsafe_address(address_bits(address_of(range_st)));
    proof_range_binary(unsafe_address(address_bits(address_of(and_ch))), 1u64,
        storage_as_records(rest_addr), ord_rr, flags, range_addr);

    BitRange mask_item = BitRange(0u64, mask);
    RangeRecords mask_rr = RangeRecords(unsafe_address(address_bits(address_of(mask_item))), 1u64);
    ProofRangeStorage changed = empty_range_storage();
    address changed_addr = unsafe_address(address_bits(address_of(changed)));
    range_set_cast(mask_rr, changed_addr, RangeCastChain(u32(BuiltinScalar::U64), scalar, scalar, scalar, 0));

    ProofRangeStorage out_st = empty_range_storage();
    address out_st_addr = unsafe_address(address_bits(address_of(out_st)));
    proof_range_binary(unsafe_address(address_bits(address_of(or_ch))), 1u64,
        storage_as_records(range_addr), storage_as_records(changed_addr), flags, out_st_addr);

    proof_range_drop(rest_addr);
    proof_range_drop(range_addr);
    proof_range_drop(changed_addr);

    ProofRecordColumns out_cols = proof_record_columns(output);
    proof_range_column_push(out_cols.ranges, out_st_addr);

    BitPattern kb = known_proof(fsv.mask, fsv.bias, src.records, src.count,
        c_function(proof_range_record), domain_row_at(proof, component));
    u64 new_mask = kb.mask & kept;
    if (new_mask != 0u64) {
        IndexDomainKey dk;
        address dk_addr = unsafe_address(address_bits(address_of(dk)));
        write_scope_known_bits(dk_addr, s_u8, new_mask, kb.value & new_mask);
        mark_proof_domain(output, 0u64, dk_addr);
    }
}

u32 parse_integer_binary_op(address op_ptr, usize op_len) on cpu {
    if (op_ptr == address()) { return 99; }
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
        u8 b1 = unsafe_position<u8>(unsafe_address(address_bits(op_ptr) + 1u64));
        if (b0 == u8(60) && b1 == u8(60)) { return 8; }
        if (b0 == u8(62) && b1 == u8(62)) { return 9; }
    }
    return 99;
}

extern "C" void proof_float_arithmetic(
    address op_ptr,
    usize op_len,
    u32 scalar,
    usize count,
    ValueProofSource left,
    ValueProofSource right,
    address below_ctx,
    cfn<bool, address, address, address, address> below_fn,
    address output
) on cpu requires nonzero(below_fn) {
    initialize_proof_record(output);
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    u32 op_code = parse_integer_binary_op(op_ptr, op_len);
    ProofRecordColumns out_cols = proof_record_columns(output);
    bool tracks_domains = scalar == u32(BuiltinScalar::F32);
    if (op_code > 3) {
        proof_range_column_resize(out_cols.ranges, count, true);
        if (tracks_domains) {
            proof_column_resize(out_cols.domains, ProofColumnKind::Domains, count);
        }
        return;
    }
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    proof_range_column_reserve(out_cols.ranges, count);
    if (tracks_domains) {
        proof_column_reserve(out_cols.domains, count, size_of<OrderedTree>());
    }
    usize i = 0u64;
    while (i < count) {
        usize ai = i % left.registers_count;
        usize bi = i % right.registers_count;
        OrderedTree dom = OrderedTree(address(), 0u64, 0u64, 0u64);
        address dom_addr = unsafe_address(address_bits(address_of(dom)));
        FloatRange fr = float_arithmetic_proof(
            BinaryOperation(op_code),
            scalar,
            value_component_input(left, ai, full_addr),
            value_component_input(right, bi, full_addr),
            domain_row_at(left.proof, ai),
            domain_row_at(right.proof, bi),
            FloatArithmeticHost(dom_addr, below_ctx, below_fn)
        );
        ProofRangeStorage st = decode_float_range(fr);
        proof_range_column_push(out_cols.ranges, unsafe_address(address_bits(address_of(st))));
        if (tracks_domains) {
            proof_column_push(out_cols.domains, dom_addr, size_of<OrderedTree>());
        } else {
            fact_tree_clear(dom_addr);
        }
        i += 1u64;
    }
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

OperandKey value_operand(ValueProofSource value, usize component) on cpu {
    if (value.constants != address()) {
        u64 bits = unsafe_position<u64>(slot_ptr(value.constants, component, size_of<u64>()));
        return constant_operand_key(scalar_u8_at(value, component), bits);
    }
    IdentityKey id = value_component_identity(value, component);
    return value_operand_key(unsafe_address(address_bits(address_of(id))));
}

BitPattern value_known_bits(ValueProofSource value, usize component, u32 scalar, FactScalarView fsv, address full_addr) on cpu {
    ProofRangeStorage tmp = empty_range_storage();
    address tmp_addr = unsafe_address(address_bits(address_of(tmp)));
    proof_component_ranges(
        scalar,
        value_component_input(value, component, full_addr),
        nonzero_flag_at(value.proof, component),
        true,
        tmp_addr
    );
    RangeRecords rr = storage_as_records(tmp_addr);
    BitPattern kb = known_proof(
        fsv.mask, fsv.bias, rr.records, rr.count,
        c_function(proof_range_record), domain_row_at(value.proof, component)
    );
    proof_range_drop(tmp_addr);
    return kb;
}

extern "C" void proof_float_sum_range(
    address input,
    usize component,
    u32 scalar,
    u64 maximum,
    address output
) on cpu {
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    ProofRecordColumns cols = proof_record_columns(input);
    FloatRange fr = float_sum_range(scalar, proof_component_input(cols.ranges, component, full_addr), maximum);
    unsafe_position<ProofRangeStorage>(output) = decode_float_range(fr);
}

extern "C" void proof_shift_known_bits(
    ValueProofSource left,
    ValueProofSource right,
    u32 scalar,
    u32 is_left,
    usize count,
    address output
) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64) { return; }
    u8 scalar_u8 = u8(scalar);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(scalar_u8))));
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    usize component = 0u64;
    while (component < count) {
        usize ai = component % left.registers_count;
        usize bi = component % right.registers_count;
        BitPattern src_bits = value_known_bits(left, ai, scalar, fsv, full_addr);
        ProofRangeStorage b_ranges = empty_range_storage();
        address b_addr = unsafe_address(address_bits(address_of(b_ranges)));
        proof_component_ranges(scalar_at(right, bi), value_component_input(right, bi, full_addr),
            nonzero_flag_at(right.proof, bi), false, b_addr);
        ProofRangeStorage cnts = empty_range_storage();
        address cnts_addr = unsafe_address(address_bits(address_of(cnts)));
        range_set_counts(storage_as_records(b_addr), cnts_addr, scalar);
        RangeRecords cnts_rr = storage_as_records(cnts_addr);
        BitPattern shifted = known_shifted(fsv.mask, fsv.bias, is_left,
            src_bits, cnts_rr.records, cnts_rr.count, c_function(proof_range_record));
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

extern "C" void proof_bitwise_known_bits(
    u32 bw_code,
    ValueProofSource left,
    ValueProofSource right,
    u32 scalar,
    usize count,
    address output
) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64 || bw_code > 2) { return; }
    u8 scalar_u8 = u8(scalar);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(scalar_u8))));
    if (fsv.kind != 0 && fsv.kind != 1) { return; }
    BitRange full = BitRange(0u64, 18446744073709551615u64);
    address full_addr = unsafe_address(address_bits(address_of(full)));
    IntegerBitwise bw = IntegerBitwise(bw_code);
    usize c = 0u64;
    while (c < count) {
        usize ai = c % left.registers_count;
        usize bi = c % right.registers_count;
        BitPattern ka = value_known_bits(left, ai, scalar, fsv, full_addr);
        BitPattern kb = value_known_bits(right, bi, scalar, fsv, full_addr);
        BitPattern out_b = known_bitwise(bw, ka, kb);
        if (out_b.mask != 0u64) {
            IndexDomainKey dk;
            address dk_addr = unsafe_address(address_bits(address_of(dk)));
            write_scope_known_bits(dk_addr, scalar_u8, out_b.mask, out_b.value);
            mark_proof_domain(output, c, dk_addr);
        }
        c += 1u64;
    }
}

extern "C" void proof_observe_integer_binary(
    u32 op_code,
    ValueProofSource left,
    ValueProofSource right,
    ValueProofSource result,
    address result_proof,
    address facts_out
) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64 || result.registers_count == 0u64) { return; }
    u8 scalar_u8 = scalar_u8_at(left, 0u64);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(scalar_u8))));
    if (fsv.kind != 0 && fsv.kind != 1) { return; }
    if (scalar_at(result, 0u64) == u32(BuiltinScalar::Bool)) { return; }
    if (op_code > 9) { return; }
    usize c = 0u64;
    while (c < result.registers_count) {
        usize ai = c % left.registers_count;
        usize bi = c % right.registers_count;
        OperandKey l_op = value_operand(left, ai);
        OperandKey r_op = value_operand(right, bi);
        IndexDomainKey dk = computed_binary_domain_key(u8(op_code), scalar_u8, l_op, r_op);
        address dk_addr = unsafe_address(address_bits(address_of(dk)));
        mark_proof_domain(result_proof, c, dk_addr);
        IdentityKey rid = value_component_identity(result, c);
        FactKey fk;
        address fk_addr = unsafe_address(address_bits(address_of(fk)));
        materialize_fact(
            FactView(1, FactKind::Index, unsafe_address(address_bits(address_of(rid))), address(),
                dk_addr, address(), 0u64, 0u64, 0, 0),
            fk_addr);
        fact_tree_insert(facts_out, fk_addr);
        c += 1u64;
    }
    project_fact_source(facts_out, ProofFactSource(result, 0u64, result.registers_count, address(), ProofFactsMode::Value, 1));
}

extern "C" void proof_observe_integer_binary_op(
    address op_ptr,
    usize op_len,
    ValueProofSource left,
    ValueProofSource right,
    ValueProofSource result,
    address result_proof,
    address facts_out
) on cpu {
    if (left.registers_count == 0u64 || right.registers_count == 0u64 || result.registers_count == 0u64) { return; }
    u8 scalar_u8 = scalar_u8_at(left, 0u64);
    FactScalarView fsv = inspect_fact_scalar(unsafe_address(address_bits(address_of(scalar_u8))));
    if (fsv.kind != 0 && fsv.kind != 1) { return; }
    if (scalar_at(result, 0u64) == u32(BuiltinScalar::Bool)) { return; }
    u32 op_code = parse_integer_binary_op(op_ptr, op_len);
    if (op_code > 9) { return; }
    if (op_code >= 5 && op_code <= 7) {
        proof_bitwise_known_bits(op_code - 5, left, right, u32(scalar_u8), result.registers_count, result_proof);
    }
    proof_observe_integer_binary(op_code, left, right, result, result_proof, facts_out);
}
