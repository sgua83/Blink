module bootstrap.call_domain;
import codec.builtin_type;
import codec.scalar_ranges;
import bootstrap.ordered_tree;
import bootstrap.fact_key;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.proof_columns;
import bootstrap.proof_origins;
import bootstrap.proof_range_storage;
import bootstrap.scalar_values;
import bootstrap.integer_ranges;
import bootstrap.float_ranges;
import bootstrap.float_proofs;
import bootstrap.known_bits;
import bootstrap.scalar_fold;

const u64 FULL_MAX = 18446744073709551615u64;

struct CallOperandOut {
    u32 present;
    OperandKey key;
    address identity;
};

address proof_primary_identity(address proof) on cpu {
    if (proof == address()) { return address(); }
    address origins = proof_record_columns(proof).origins;
    if (unsafe_position<OrderedTree>(origins).count == 0u64) { return address(); }
    return origin_list_get(origin_row(origins, 0u64), 0u64);
}

u32 proof_first_nonzero(address proof) on cpu {
    if (proof == address()) { return 0; }
    ProofColumn nz = unsafe_position<ProofColumn>(proof_record_columns(proof).nonzero);
    if (nz.count == 0u64) { return 0; }
    return u32(unsafe_position<u8>(nz.rows) != u8(0));
}

address proof_first_domains(address proof) on cpu {
    if (proof == address()) { return address(); }
    ProofColumn doms = unsafe_position<ProofColumn>(proof_record_columns(proof).domains);
    if (doms.count == 0u64) { return address(); }
    return doms.rows;
}

address proof_first_condition(address proof) on cpu {
    if (proof == address()) { return address(); }
    return condition_field(proof_record_columns(proof).conditions, 0u64);
}

RangeRecords proof_first_intervals(address proof, address full_slot) on cpu {
    if (proof != address()) {
        ProofColumn ranges = unsafe_position<ProofColumn>(proof_record_columns(proof).ranges);
        if (ranges.count > 0u64) {
            ProofRangeSpan sp = proof_range_span(ranges.rows);
            return RangeRecords(sp.rows, sp.count);
        }
    }
    unsafe_position<BitRange>(full_slot) = BitRange(0u64, FULL_MAX);
    return RangeRecords(full_slot, 1u64);
}

OriginSpan bound_origins(BoundInput input) on cpu {
    if (input.binding.kind == CallInputKind::Proof) {
        address origins = proof_record_columns(input.binding.proof).origins;
        if (unsafe_position<OrderedTree>(origins).count == 0u64) {
            return OriginSpan(address(), 0u64);
        }
        OriginStorageView view = origin_storage_view(origin_row(origins, 0u64));
        return OriginSpan(view.records, view.count);
    }
    if (input.binding.kind == CallInputKind::Original) {
        return OriginSpan(input.original, 1u64);
    }
    return OriginSpan(address(), 0u64);
}

BoundInput lookup_bound(CallLookupState state, address identity) on cpu requires nonzero(state.lookup) {
    CallInputBinding b = state.lookup(state.context, identity);
    if (b.kind == CallInputKind::Proof) {
        return BoundInput(b, identity, proof_primary_identity(b.proof), proof_first_nonzero(b.proof));
    }
    if (b.kind == CallInputKind::Original) {
        return BoundInput(b, identity, identity, 0);
    }
    return BoundInput(b, identity, address(), 0);
}

bool has_bound(BoundInput input) on cpu {
    return input.binding.kind != CallInputKind::Missing;
}

address bound_proof(BoundInput input) on cpu {
    return input.binding.kind == CallInputKind::Proof ? input.binding.proof : address();
}

u32 proof_boolean_constant(address proof) on cpu {
    address cond = proof_first_condition(proof);
    if (cond == address()) { return 2; }
    ProofConditionCases cases = borrowed_condition_cases(cond);
    bool no_imp = unsafe_position<StoredClause>(cases.no).kind == StoredClauseKind::Impossible;
    bool yes_imp = unsafe_position<StoredClause>(cases.yes).kind == StoredClauseKind::Impossible;
    if (no_imp && !yes_imp) { return 1; }
    if (!no_imp && yes_imp) { return 0; }
    return 2;
}

BitRange bound_range_hull(address proof, u64 mask, bool restricted) on cpu {
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(proof, address_of(full));
    if (!restricted) { return proof_range_hull(iv); }
    ProofRangeStorage tmp = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
    range_set_restrict(iv, address_of(tmp), 0u64, mask);
    ProofRangeSpan sp = proof_range_span(address_of(tmp));
    BitRange hull = proof_range_hull(RangeRecords(sp.rows, sp.count));
    proof_range_drop(address_of(tmp));
    return hull;
}

BitPattern call_common_bits(address proof, u8 from, u8 low, u8 extended, u8 to) on cpu {
    FactScalarView f_info = inspect_fact_scalar(address_of(from));
    if (f_info.kind >= 2 || inspect_fact_scalar(address_of(low)).kind >= 2
        || inspect_fact_scalar(address_of(extended)).kind >= 2
        || inspect_fact_scalar(address_of(to)).kind >= 2) {
        return BitPattern(0u64, 0u64);
    }
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(proof, address_of(full));
    BitPattern bits = known_proof(f_info.mask, f_info.bias, iv.records, iv.count,
        c_function(proof_range_record), proof_first_domains(proof));
    if (bits.mask == 0u64) { return BitPattern(0u64, 0u64); }
    array<u8,3> targets = array<u8,3>(low, extended, to);
    return known_cast_path(address_of(from), address_of(targets[0]), 3u64, 3u64, bits);
}

extern "C" address map_identity_cb(address context, address identity) on cpu {
    CallLookupState state = unsafe_position<CallLookupState>(context);
    if (state.lookup == cfn<CallInputBinding,address,address>()) { return address(); }
    return lookup_bound(state, identity).identity;
}

struct IndexBindCtx {
    CallLookupState state;
    address actual_identity;
};

extern "C" CallIndexInput index_bind_cb(address context, address identity) on cpu {
    IndexBindCtx ctx = unsafe_position<IndexBindCtx>(context);
    if (ctx.state.lookup == cfn<CallInputBinding,address,address>()) {
        return CallIndexInput(0u64, 0u64, 0u64, 0);
    }
    BoundInput input = lookup_bound(ctx.state, identity);
    if (!has_bound(input)) { return CallIndexInput(0u64, 0u64, 0u64, 0); }
    unsafe_position<IndexBindCtx>(context).actual_identity = input.identity;
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(bound_proof(input), address_of(full));
    BitRange first = iv.count > 0u64 ? proof_range_record(iv.records, 0u64) : BitRange(0u64, 0u64);
    return CallIndexInput(first.lower, first.upper, iv.count, u32(input.identity != address()));
}

CallOperandOut bind_index_operand(CallLookupState state, address identity, bool affine,
    u64 scale_low, u64 scale_high, u64 offset_low, u64 offset_high) on cpu requires nonzero(state.lookup) {
    IndexBindCtx ctx = IndexBindCtx(state, address());
    CallIndexAffine aff = CallIndexAffine(u32(affine), IntegerWide(scale_low, scale_high), IntegerWide(offset_low, offset_high));
    CallIndexBinding res = bind_call_index(address_of(ctx), identity, aff, c_function(index_bind_cb));
    if (res.kind == CallIndexKind::Unbound) {
        return CallOperandOut(0, constant_operand_key(u8(u32(BuiltinScalar::U32)), 0u64), address());
    }
    if (res.kind == CallIndexKind::Identity) {
        if (ctx.actual_identity == address()) {
            return CallOperandOut(0, constant_operand_key(u8(u32(BuiltinScalar::U32)), 0u64), address());
        }
        return CallOperandOut(1, value_operand_key(ctx.actual_identity), ctx.actual_identity);
    }
    return CallOperandOut(1, constant_operand_key(u8(u32(BuiltinScalar::U32)), res.bits), address());
}

struct IntegerCallCtx {
    CallLookupState state;
    array<BitRange,2> full;
};

extern "C" IntegerCallBinding integer_call_cb(address context, u32 side, address identity) on cpu {
    IntegerCallCtx ctx = unsafe_position<IntegerCallCtx>(context);
    if (ctx.state.lookup == cfn<CallInputBinding,address,address>()) {
        return IntegerCallBinding(0, address(), address(), 0u64);
    }
    BoundInput input = lookup_bound(ctx.state, identity);
    if (!has_bound(input)) { return IntegerCallBinding(0, address(), address(), 0u64); }
    address full_slot = side == 0 ? address_of(unsafe_position<IntegerCallCtx>(context).full[0])
        : address_of(unsafe_position<IntegerCallCtx>(context).full[1]);
    RangeRecords iv = proof_first_intervals(bound_proof(input), full_slot);
    return IntegerCallBinding(1, input.identity, iv.records, iv.count);
}

IntegerCallOperand to_integer_call_operand(address operand) on cpu {
    address id = operand_identity(operand);
    if (id != address()) {
        return IntegerCallOperand(1, id, 0u64);
    }
    NumericOperand op = capture_key_operand(operand);
    return IntegerCallOperand(2, address(), op.bits);
}

CallOperandOut from_integer_call_operand(IntegerCallOperand mapped, address original, u8 scalar) on cpu {
    if (mapped.kind == 0) {
        return CallOperandOut(0, constant_operand_key(scalar, 0u64), address());
    }
    if (mapped.kind == 1) {
        return CallOperandOut(1, value_operand_key(mapped.identity), mapped.identity);
    }
    if (capture_key_operand(original).kind == OperandKind::Constant) {
        return CallOperandOut(1, unsafe_position<OperandKey>(original), address());
    }
    return CallOperandOut(1, constant_operand_key(scalar, mapped.bits), address());
}

DomainProjectionOut project_computed_domain(address domain, CallLookupState state,
    address out_domain, address out_ranges, bool with_ranges) on cpu requires nonzero(state.lookup) {
    ComputedDomainView view = inspect_computed_domain(domain);
    if (view.is_selection == 0) {
        IntegerCallCtx ctx = IntegerCallCtx(state, array<BitRange,2>(BitRange(0u64, FULL_MAX), BitRange(0u64, FULL_MAX)));
        IntegerCallOperand left = to_integer_call_operand(view.left);
        IntegerCallOperand right = to_integer_call_operand(view.right);
        IntegerCallResult res = project_integer_call(address_of(ctx), u32(view.operation), u32(view.scalar),
            left, right, u32(with_ranges), out_ranges, c_function(integer_call_cb));
        if (res.present == 0) { return DomainProjectionOut(0, 0); }
        CallOperandOut a = from_integer_call_operand(res.left, view.left, view.scalar);
        CallOperandOut b = from_integer_call_operand(res.right, view.right, view.scalar);
        u32 has_dom = 0;
        if (a.present != 0 && b.present != 0) {
            unsafe_position<IndexDomainKey>(out_domain) = computed_binary_domain_key(view.operation, view.scalar, a.key, b.key);
            has_dom = 1;
        }
        return DomainProjectionOut(has_dom, res.has_ranges);
    }
    SelectorKeyView sel = inspect_selector_key(view.selector);
    if (sel.kind == 1) {
        CallOperandOut bound = bind_index_operand(state, sel.base, true,
            sel.scale_low, sel.scale_high, sel.offset_low, sel.offset_high);
        if (bound.present == 0) { return DomainProjectionOut(0, 0); }
        if (bound.key.kind == OperandKind::Value) {
            unsafe_position<IndexDomainKey>(out_domain) = computed_selection_domain_key(1, bound.key, bound.identity,
                sel.scale_low, sel.scale_high, sel.offset_low, sel.offset_high);
            return DomainProjectionOut(1, 0);
        }
        unsafe_position<IndexDomainKey>(out_domain) = computed_selection_domain_key(0, bound.key, address(), 0u64, 0u64, 0u64, 0u64);
        if (with_ranges) {
            range_set_interval(out_ranges, bound.key.first, bound.key.first);
            return DomainProjectionOut(1, 1);
        }
        return DomainProjectionOut(1, 0);
    }
    address op_id = operand_identity(sel.operand);
    OperandKey mapped_op = unsafe_position<OperandKey>(sel.operand);
    if (op_id != address()) {
        CallOperandOut bound = bind_index_operand(state, op_id, false, 0u64, 0u64, 0u64, 0u64);
        if (bound.present == 0) { return DomainProjectionOut(0, 0); }
        mapped_op = bound.key;
    }
    unsafe_position<IndexDomainKey>(out_domain) = computed_selection_domain_key(sel.kind, mapped_op, address(), 0u64, 0u64, 0u64, 0u64);
    if (with_ranges && sel.kind == 0 && mapped_op.kind == OperandKind::Constant) {
        range_set_interval(out_ranges, mapped_op.first, mapped_op.first);
        return DomainProjectionOut(1, 1);
    }
    return DomainProjectionOut(1, 0);
}

DomainProjectionOut project_floating_domain(address domain, CallLookupState state,
    address out_domain, address out_ranges, bool with_ranges) on cpu requires nonzero(state.lookup) {
    FloatingBoundView view = inspect_floating_bound(domain);
    BoundInput input = lookup_bound(state, view.origin);
    if (!has_bound(input)) { return DomainProjectionOut(0, 0); }
    BitRange full = BitRange(0u64, FULL_MAX);
    RangeRecords iv = proof_first_intervals(bound_proof(input), address_of(full));
    FactScalarView scalar_info = inspect_fact_scalar(view.scalar);
    bool include_numeric = with_ranges && view.upper_form != 0;
    f64 scale = bitcast_f64(view.scale);
    f64 offset = bitcast_f64(view.offset);
    f64 reciprocal = bitcast_f64(view.reciprocal);
    FloatBoundProjection proj = float_bound_at_call(
        RangeInput(iv.records, iv.count, c_function(proof_range_record)),
        scalar_info.mask, BitRange(view.lower, view.upper), scale, offset, reciprocal, include_numeric);
    if (proj.source.lower > proj.source.upper) { return DomainProjectionOut(0, 0); }
    u32 has_dom = 0;
    if (input.identity != address()) {
        unsafe_position<IndexDomainKey>(out_domain) = floating_bound_key(
            input.identity, unsafe_position<u8>(view.scalar),
            proj.source.lower, proj.source.upper,
            view.scale, view.offset, view.reciprocal, view.upper_form != 0);
        has_dom = 1;
    }
    u32 has_rng = 0;
    if (include_numeric) {
        if (proj.range.state == 1) {
            range_set_interval(out_ranges, proj.range.lower, proj.range.upper);
        } else if (proj.range.state != 2) {
            range_set_full(out_ranges);
        }
        has_rng = 1;
    }
    return DomainProjectionOut(has_dom, has_rng);
}

DomainProjectionOut project_call_domain(address domain, CallLookupState state,
    address out_domain, address out_ranges, bool with_ranges) on cpu requires nonzero(state.lookup) {
    DomainKind kind = unsafe_position<DomainKind>(domain);
    if (kind == DomainKind::Computed) {
        return project_computed_domain(domain, state, out_domain, out_ranges, with_ranges);
    }
    if (kind == DomainKind::Floating) {
        return project_floating_domain(domain, state, out_domain, out_ranges, with_ranges);
    }
    bool ok = map_simple_domain(domain, out_domain, address_of(state), c_function(map_identity_cb));
    return DomainProjectionOut(u32(ok), 0);
}

extern "C" u32 bind_call_operand(address operand, address out_operand, CallLookupState state) on cpu requires nonzero(state.lookup) {
    address op_id = operand_identity(operand);
    if (op_id == address()) {
        unsafe_position<OperandKey>(out_operand) = unsafe_position<OperandKey>(operand);
        return 1;
    }
    CallOperandOut bound = bind_index_operand(state, op_id, false, 0u64, 0u64, 0u64, 0u64);
    if (bound.present == 0) { return 0; }
    unsafe_position<OperandKey>(out_operand) = bound.key;
    return 1;
}

extern "C" u32 bind_call_selector(address selector, address out_selector, CallLookupState state) on cpu requires nonzero(state.lookup) {
    unsafe_position<array<u64,10>>(out_selector) = array<u64,10>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64);
    SelectorKeyView sel = inspect_selector_key(selector);
    if (sel.kind == 1) {
        CallOperandOut bound = bind_index_operand(state, sel.base, true,
            sel.scale_low, sel.scale_high, sel.offset_low, sel.offset_high);
        if (bound.present == 0) { return 0; }
        if (bound.key.kind == OperandKind::Value) {
            unsafe_position<u32>(out_selector) = 1;
            unsafe_position<IdentityKey>(unsafe_address(address_bits(out_selector) + 8u64))
                = make_key_identity(capture_key_identity(bound.identity));
            unsafe_position<u64>(unsafe_address(address_bits(out_selector) + 48u64)) = sel.scale_low;
            unsafe_position<u64>(unsafe_address(address_bits(out_selector) + 56u64)) = sel.scale_high;
            unsafe_position<u64>(unsafe_address(address_bits(out_selector) + 64u64)) = sel.offset_low;
            unsafe_position<u64>(unsafe_address(address_bits(out_selector) + 72u64)) = sel.offset_high;
            return 1;
        }
        unsafe_position<u32>(out_selector) = 0;
        unsafe_position<OperandKey>(unsafe_address(address_bits(out_selector) + 8u64)) = bound.key;
        return 1;
    }
    OperandKey mapped = unsafe_position<OperandKey>(sel.operand);
    address op_id = operand_identity(sel.operand);
    if (op_id != address()) {
        CallOperandOut bound = bind_index_operand(state, op_id, false, 0u64, 0u64, 0u64, 0u64);
        if (bound.present == 0) { return 0; }
        mapped = bound.key;
    }
    unsafe_position<u32>(out_selector) = sel.kind;
    unsafe_position<OperandKey>(unsafe_address(address_bits(out_selector) + 8u64)) = mapped;
    return 1;
}

