module bootstrap.prefix_facts_capture;
import blink.windows.native_rows;
import bootstrap.fact_key;
import bootstrap.scalar_values;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.condition_slot_fields;
import bootstrap.proof_projection;
import bootstrap.prefix_facts_proof;

struct ElementObservedBits { BitPattern known; u32 visible; };
ElementObservedBits observed_element_range(address scalar,RangeInput ranges,address domains) on cpu
    requires nonzero(ranges.get) {
    let encoding=inspect_fact_scalar(scalar);
    BitPattern known=BitPattern(0u64,0u64);
    if(encoding.kind<=1){
        known=known_proof(encoding.mask,encoding.bias,ranges.values,ranges.count,ranges.get,domains);
    }
    return ElementObservedBits(known,u32(visible_element_range(encoding,ranges,known)));
}
struct CapturedLengthRow { usize member; usize tail; usize next_group; };
address captured_length_row(address rows, usize index) on cpu {
    return unsafe_address(address_bits(rows) + index * size_of<CapturedLengthRow>());
}
extern "C" void collect_captured_lengths(address context, usize count,
    cfn<u32,address,usize,usize> same, cfn<void,address,CapturedLengthPair> emit) on cpu
    requires nonzero(same) requires nonzero(emit) {
    if (count < 2u64) { return; }
    let rows = alloc_bytes(count * size_of<CapturedLengthRow>());
    if (rows == address()) { abort_memory(); }
    usize first = count;
    usize last = count;
    usize binding = 0u64;
    while (binding < count) {
        unsafe_position<CapturedLengthRow>(captured_length_row(rows, binding)) = CapturedLengthRow(count, binding, count);
        usize group = first;
        while (group != count && same(context, binding, group) == 0) {
            group = unsafe_position<CapturedLengthRow>(captured_length_row(rows, group)).next_group;
        }
        if (group == count) {
            if (first == count) { first = binding; }
            else { unsafe_position<CapturedLengthRow>(captured_length_row(rows, last)).next_group = binding; }
            last = binding;
        } else {
            let tail = unsafe_position<CapturedLengthRow>(captured_length_row(rows, group)).tail;
            unsafe_position<CapturedLengthRow>(captured_length_row(rows, tail)).member = binding;
            unsafe_position<CapturedLengthRow>(captured_length_row(rows, group)).tail = binding;
        }
        binding += 1u64;
    }
    usize group = first;
    while (group != count) {
        let row = unsafe_position<CapturedLengthRow>(captured_length_row(rows, group));
        usize binding_index = row.member;
        while (binding_index != count) {
            emit(context, CapturedLengthPair(group, binding_index));
            binding_index = unsafe_position<CapturedLengthRow>(captured_length_row(rows, binding_index)).member;
        }
        group = row.next_group;
    }
    free_bytes(rows);
}
u32 impl_capture_elements_from(CallAccess access) on cpu {
    return (access == CallAccess::Read || access == CallAccess::InOut) ? 1 : 0;
}
usize captured_element_component(read CapturedElementLayout layout, ElementContractField projected,
    u32 scalar, cfn<ElementContractField,address,usize> field) on cpu requires nonzero(field) {
    let word = layout.base + projected.span.word;
    usize component = 0u64;
    while (true) {
        let root = field(layout.root, component);
        if (root.span.word == word && u32(unsafe_position<u8>(root.scalar)) == scalar) {
            return component;
        }
        component += 1u64;
    }
}
extern "C" void impl_collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, cfn<ElementContractField,address,usize> field,
    cfn<address,address,usize,address> observe, cfn<u32,address,usize,usize,u64,u32> index_known,
    cfn<void,address,ElementContractFact> emit) on cpu
    requires nonzero(field) requires nonzero(observe)
    requires nonzero(index_known) requires nonzero(emit) {
    usize index = 0u64;
    while (index < layout.width) {
        let projected = field(layout.projected, index);
        let scalar = u32(unsafe_position<u8>(projected.scalar));
        if (scalar != u32(BuiltinScalar::Bool)) {
            let component = captured_element_component(layout, projected, scalar, field);
            ProofRangeStorage observed = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
            let storage = unsafe_address(address_bits(address_of(observed)));
            let domains = observe(model, component, storage);
            let records = proof_range_records(storage);
            let count = unsafe_position<ProofRangeStorage>(storage).count;
            if (scalar == u32(BuiltinScalar::U32)) {
                let upper = count == 0u64 ? 0u64 : proof_range_record(records, count - 1u64).upper;
                usize target = 0u64;
                while (target < layout.targets) {
                    if (index_known(context, component, target, upper, u32(count != 0u64)) != 0) {
                        emit(output, ElementContractFact(layout.binding, projected.span.word, 1,
                            target, address(), BitPattern(0u64, 0u64), address(), 0u64));
                    }
                    target += 1u64;
                }
            }
            let range = observed_element_range(projected.scalar,
                RangeInput(records, count, c_function(proof_range_record)), domains);
            if (range.visible != 0) {
                emit(output, ElementContractFact(layout.binding, projected.span.word, 0,
                    0u64, projected.scalar, range.known, records, count));
            }
            proof_range_drop(storage);
        }
        index += 1u64;
    }
}
void impl_capture_uniform_range(CapturedUniformRangeInput input, RangeInput observed, address output,
    cfn<void,address,BitRange> append) on cpu requires nonzero(observed.get) requires nonzero(append) {
    if (input.nonzero == 0 && observed.count == 1u64) {
        let full = observed.get(observed.values, 0u64);
        if (full.lower == 0u64 && full.upper == input.mask) { return; }
    }
    u64 i = 0u64;
    while (i < observed.count) {
        let item = observed.get(observed.values, i);
        if (input.nonzero != 0 && item.lower <= input.zero && input.zero <= item.upper) {
            if (item.lower < input.zero) { append(output, BitRange(item.lower, input.zero - 1u64)); }
            if (input.zero < item.upper) { append(output, BitRange(input.zero + 1u64, item.upper)); }
        } else {
            append(output, item);
        }
        i += 1u64;
    }
}
bool integer_scope_scalar(address scalar) on cpu {
    let kind = inspect_fact_scalar(scalar).kind;
    return kind == 0 || kind == 1;
}
void narrow_scope_casts(address proof,usize component,address facts) on cpu {
    let domains=sparse_proof_domain(proof,component);
    if(domains==address()){return;}
    OrderedTree selected = OrderedTree(address(), 0u64, 0u64, 0u64);
    address result = address_of(selected);
    FactCursor cursor = domain_tree_cursor(domains);
    let sets = array<address,1>(facts);
    while (true) {
        let domain = domain_tree_next(domains, address_of(cursor), 0);
        if (domain == address()) { break; }
        let cast = inspect_common_range(domain);
        if (cast.identity == address()) { continue; }
        address extended = unsafe_address(address_bits(cast.targets) + 1u64);
        address target = unsafe_address(address_bits(cast.targets) + 2u64);
        if (!integer_scope_scalar(cast.source) || !integer_scope_scalar(cast.targets)
            || !integer_scope_scalar(extended) || !integer_scope_scalar(target)) { continue; }
        let bits = known_fact_values(address_of(sets), 1u64, cast.identity, cast.source);
        if (bits.present == 0) { continue; }
        let narrowed = known_cast_path(cast.source, cast.targets, 3u64, 3u64, bits.pattern);
        if (narrowed.mask == 0u64) { continue; }
        IndexDomainKey output;
        let raw = unsafe_address(address_bits(address_of(output)));
        write_scope_known_bits(raw, unsafe_position<u8>(target), narrowed.mask, narrowed.value);
        domain_tree_insert(result, raw);
    }
    cursor = domain_tree_cursor(result);
    while (true) {
        let domain = domain_tree_next(result, address_of(cursor), 0);
        if (domain == address()) { break; }
        bind_sparse_proof_domain(proof,component,domain);
    }
    fact_tree_clear(result);
}
void impl_apply_scope_proof(ProofScalarRows scalars,usize width,address facts,address proof) on cpu {
    address origins = proof_record_columns(proof).origins;
    usize origin_count = origin_storage_view(origins).count;
    usize index = 0u64;
    while (index < width) {
        let i = index;
        index += 1u64;
        narrow_scope_casts(proof,i,facts);
        if (i >= origin_count) { continue; }
        let row = origin_row(origins, i);
        FactCursor cursor = fact_tree_cursor(facts);
        while (true) {
            let entry = fact_tree_next(facts, address_of(cursor), 0);
            if (entry == address()) { break; }
            let fact = inspect_fact(entry);
            if (fact.kind == FactKind::Equal || fact.kind == FactKind::NotEqual
                || fact.kind == FactKind::Below || fact.kind == FactKind::Predicate) { continue; }
            if (origin_list_contains(row, fact.first)) {
                refine_sparse_proof_fact(proof,i,sparse_proof_scalar(scalars,i),fact);
            }
        }
    }
}
