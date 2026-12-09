module bootstrap.prefix_facts_capture;
import bootstrap.fact_key;
import bootstrap.scalar_values;
import bootstrap.proof_range_storage;
import bootstrap.proof_ranges;
import bootstrap.known_bits;
import bootstrap.scalar_fold;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.clause_storage;
import bootstrap.prefix_facts_proof;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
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
void impl_collect_captured_lengths(address context, usize count, CapturedLengthHost host) on cpu
    requires nonzero(host.same) requires nonzero(host.emit) {
    if (count < 2u64) { return; }
    let heap = GetProcessHeap();
    let rows = HeapAlloc(heap, 0, count * size_of<CapturedLengthRow>());
    if (rows == address()) { abort(); }
    usize first = count;
    usize last = count;
    usize binding = 0u64;
    while (binding < count) {
        unsafe_position<CapturedLengthRow>(captured_length_row(rows, binding)) = CapturedLengthRow(count, binding, count);
        usize group = first;
        while (group != count && host.same(context, binding, group) == 0) {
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
            host.emit(context, CapturedLengthPair(group, binding_index));
            binding_index = unsafe_position<CapturedLengthRow>(captured_length_row(rows, binding_index)).member;
        }
        group = row.next_group;
    }
    HeapFree(heap, 0, rows);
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
void impl_collect_captured_elements(CapturedElementLayout layout, address model, address context,
    address output, CapturedElementHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.observe)
    requires nonzero(host.index_known) requires nonzero(host.emit) {
    usize field = 0u64;
    while (field < layout.width) {
        let projected = host.field(layout.projected, field);
        let scalar = u32(unsafe_position<u8>(projected.scalar));
        if (scalar != u32(BuiltinScalar::Bool)) {
            let component = captured_element_component(layout, projected, scalar, host.field);
            ProofRangeStorage observed = ProofRangeStorage(0u64, BitRange(0u64, 0u64));
            let storage = unsafe_address(address_bits(address_of(observed)));
            let domains = host.observe(model, component, storage);
            let records = proof_range_records(storage);
            let count = unsafe_position<ProofRangeStorage>(storage).count;
            if (scalar == u32(BuiltinScalar::U32)) {
                let upper = count == 0u64 ? 0u64 : proof_range_record(records, count - 1u64).upper;
                usize target = 0u64;
                while (target < layout.targets) {
                    if (host.index_known(context, component, target, upper, u32(count != 0u64)) != 0) {
                        host.emit(output, ElementContractFact(layout.binding, projected.span.word, 1,
                            target, address(), BitPattern(0u64, 0u64), address(), 0u64));
                    }
                    target += 1u64;
                }
            }
            let range = observed_element_range(projected.scalar,
                RangeInput(records, count, c_function(proof_range_record)), domains);
            if (range.visible != 0) {
                host.emit(output, ElementContractFact(layout.binding, projected.span.word, 0,
                    0u64, projected.scalar, range.known, records, count));
            }
            proof_range_drop(storage);
        }
        field += 1u64;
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
u32 impl_known_index(address domains, address target, u32 minimum, address context, KnownIndexHost host)
    on cpu requires nonzero(host.same_length) requires nonzero(host.upper) requires nonzero(host.next_length) {
    if (domain_tree_contains(domains, target) != 0) { return 1; }
    if (unsafe_position<DomainKind>(target) == DomainKind::Data) {
        let binding = unsafe_position<usize>(unsafe_address(address_bits(target) + 8u64));
        FactCursor cursor = domain_tree_cursor(domains);
        while (true) {
            let key = domain_tree_next(domains, address_of(cursor), 0);
            if (key == address()) { break; }
            if (unsafe_position<DomainKind>(key) == DomainKind::Data) {
                let other = unsafe_position<usize>(unsafe_address(address_bits(key) + 8u64));
                if (host.same_length(context, binding, other) != 0) { return 1; }
            }
        }
    }
    let upper = host.upper(context);
    if (upper.present == 0 || upper.value < u64(minimum)) { return 1; }
    while (true) {
        let length = host.next_length(context);
        if (length == KnownIndexLength::Match) { return 1; }
        if (length == KnownIndexLength::Exhausted) { return 0; }
    }
}
address conjoin_index_path(address left, address right) on cpu {
    let combined = combine_clause_both(left, right);
    clause_release(left);
    clause_release(right);
    return combined;
}
void add_index_path_fact(address facts, FactView view) on cpu {
    FactKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    materialize_fact(view, raw);
    fact_tree_insert(facts, raw);
}
u32 impl_scoped_index(ScopedIndexInput input, address environment, address context, ScopedIndexHost host)
    on cpu requires nonzero(host.condition) requires nonzero(host.length) requires nonzero(host.overlaps) {
    let available = checked_clause_facts(environment);
    address known = combine_clause_both(input.path, available);
    clause_release(available);
    usize part = 0u64;
    while (part <= input.lengths) {
        let cases = host.condition(context, part);
        if (cases.no != address()) {
            known = conjoin_index_path(known, combine_clause_either(cases.no, cases.yes));
        }
        part += 1u64;
    }

    OrderedTree outside = OrderedTree(address(), 0u64, 0u64, 0u64);
    let violations = address_of(outside);
    let scalar = u8(u32(BuiltinScalar::U32));
    let unsigned32 = address_of(scalar);
    add_index_path_fact(violations, FactView(1, FactKind::Outside, input.identity, address(),
        input.domain, address(), 0u64, 0u64, 0, 0));
    add_index_path_fact(violations, fact_bound(input.identity, unsigned32, u64(input.limit), 1));
    usize length = 0u64;
    while (length < input.lengths) {
        OrderedTree facts = OrderedTree(address(), 0u64, 0u64, 0u64);
        let origins = host.length(context, length, address_of(facts));
        known = conjoin_index_path(known, checked_clause_facts(address_of(facts)));
        usize origin = 0u64;
        while (origin < origins.count) {
            let identity = unsafe_address(address_bits(origins.identities) + origin * size_of<NumericIdentity>());
            add_index_path_fact(violations, FactView(1, FactKind::Below, identity, input.identity,
                address(), unsigned32, 0u64, 0u64, 0, 0));
            origin += 1u64;
        }
        length += 1u64;
    }
    let rejected = checked_clause_facts(violations);
    let overlaps = host.overlaps(known, rejected);
    clause_release(rejected);
    clause_release(known);
    return u32(overlaps == 0);
}
extern "C" void RtlMoveMemory(address output, address input, usize bytes) on cpu from "KERNEL32.dll";
bool resource_length_key(address key, address target) on cpu {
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
        RtlMoveMemory(unsafe_address(address_bits(key) + 8u64),
            unsafe_address(address_bits(target) + 8u64), bytes);
    }
    return true;
}
u32 retain_resource_length(ResourceLengthMode mode, u32 bound, address proof, usize component, address context,
    ResourceLengthHost host) on cpu requires nonzero(host.measure) requires nonzero(host.emit) {
    let value = host.measure(context, proof, component);
    if (mode == ResourceLengthMode::LowerAndProofs) { host.emit(context, proof, component); }
    return mode == ResourceLengthMode::Upper ? min(bound, value) : max(bound, value);
}
u32 impl_resource_length_query(address target, ResourceLengthMode mode, u32 initial, address selected,
    address context, ResourceLengthHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.field) requires nonzero(host.measure) requires nonzero(host.emit) {
    IndexDomainKey key;
    let raw = unsafe_address(address_bits(address_of(key)));
    u32 bound = initial;
    if (mode != ResourceLengthMode::Upper && unsafe_position<DomainKind>(target) == DomainKind::Fixed) {
        bound = unsafe_position<u32>(unsafe_address(address_bits(target) + 4u64));
    }
    if (resource_length_key(raw, target)) {
        ResourceLengthSource source = host.next(context);
        while (source.proof != address()) {
            usize component = 0u64;
            while (component < source.width) {
                let value = host.field(source, component);
                if (value.scalar == u32(BuiltinScalar::U32) && value.domains != address() &&
                    domain_tree_contains(value.domains, raw) != 0) {
                    bound = retain_resource_length(mode, bound, source.proof, component, context, host);
                }
                component += 1u64;
            }
            source = host.next(context);
        }
    }
    if (selected != address()) {
        bound = retain_resource_length(mode, bound, selected, 0u64, context, host);
    }
    return bound;
}
bool integer_scope_scalar(address scalar) on cpu {
    let kind = inspect_fact_scalar(scalar).kind;
    return kind == 0 || kind == 1;
}
void narrow_scope_casts(address columns,usize component,address facts,
    cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu requires nonzero(grow) {
    let domains=sparse_proof_domain(columns,component);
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
        bind_sparse_proof_domain(columns,component,domain,grow);
    }
    fact_tree_clear(result);
}
void impl_apply_scope_proof(ProofScalarRows scalars,usize width,address origins,usize origin_count,
    address facts,address columns,cfn<ProofColumnSpan,address,SparseProofColumn,usize> grow) on cpu
    requires nonzero(grow) {
    usize index = 0u64;
    while (index < width) {
        let i = index;
        index += 1u64;
        narrow_scope_casts(columns,i,facts,grow);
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
                refine_sparse_proof_fact(columns,i,sparse_proof_scalar(scalars,i),fact,grow);
            }
        }
    }
}
