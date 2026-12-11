module bootstrap.call_arguments_address;
import bootstrap.proof_origins;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;

u32 walk_address_source_edge(address edge, address active, AddressSourceWalk walk, address context,
    cfn<AddressSourceInfo,address,address> inspect, cfn<u32,address> possible,
    cfn<u32,address,address,address> visit) on cpu
    requires nonzero(inspect) requires nonzero(possible) requires nonzero(visit) {
    if (possible(active) == 0) { return 1; }
    let tag = inspect(edge, address()).tag;
    if (tag == AddressSourceTag::Position) {
        return visit(context, edge, active);
    }
    return walk == AddressSourceWalk::Write && tag == AddressSourceTag::Inactive ? 1 : 0;
}
u32 impl_walk_address_sources(BorrowEdgeGroup sources, u32 unavailable, AddressSourceWalk walk,
    address path, address context,
    cfn<AddressSourceInfo,address,address> inspect, cfn<u32,address> possible,
    cfn<u32,address,address,address> visit) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect)
    requires nonzero(possible) requires nonzero(visit) {
    if (unavailable != 0) { return 0; }
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return 1; }
        address when_slot = borrow_edge_condition(sources, edge);
        if (path != address()) {
            address combined = combine_clause_both(unsafe_position<address>(path), unsafe_position<address>(when_slot));
            let ok = walk_address_source_edge(edge, address_of(combined), walk, context, inspect, possible, visit);
            clause_release(combined);
            if (ok == 0) { return 0; }
        } else if (walk_address_source_edge(edge, when_slot, walk, context, inspect, possible, visit) == 0) {
            return 0;
        }
    }
}
void impl_normalize_address_origin(address sources, u32 pending, address base, address context,
    cfn<AddressSourceInfo,address,address> inspect,
    cfn<void,address,OriginSourceAction,address,address> emit) on cpu
    requires nonzero(inspect) requires nonzero(emit) {
    if (sources == address()) {
        emit(context, OriginSourceAction::Direct, address(), address());
        return;
    }
    let group = unsafe_position<BorrowEdgeGroup>(sources);
    FactCursor cursor = ordered_tree_cursor(group.tree, group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree, group.stride, address_of(cursor), 0);
        if (edge == address()) { break; }
        let info = inspect(edge, base);
        OriginSourceAction action = OriginSourceAction::Retain;
        if (info.tag == AddressSourceTag::Position && info.same_layout != 0) {
            action = OriginSourceAction::Project;
        } else if (info.tag == AddressSourceTag::Inactive) {
            action = OriginSourceAction::Inactive;
        } else if (info.tag == AddressSourceTag::External) {
            action = OriginSourceAction::External;
        }
        emit(context, action, edge, borrow_edge_condition(group, edge));
    }
    if (pending != 0) {
        emit(context, OriginSourceAction::Pending, address(), address());
    }
}
usize find_address_component(u32 word, PartSlice parts) on cpu {
    usize index = 0u64;
    while (index < parts.count && part_word(parts, index) != word) { index += 1u64; }
    return index;
}
OriginProjectionResult impl_project_address_origin(OriginProjectionInput input) on cpu {
    usize slot = 0u64;
    while (slot < input.selected_count) {
        u32 field_word = unsafe_position<u32>(unsafe_address(address_bits(input.selected_words) + slot * 4u64));
        u8 field_init = unsafe_position<u8>(unsafe_address(address_bits(input.selected_init) + slot));
        let index = find_address_component(field_word, input.parent_parts);
        if (index == input.parent_parts.count) { return OriginProjectionResult::Missing; }
        u32 parent_word = unsafe_position<u32>(unsafe_address(address_bits(input.parent_words) + index * 4u64));
        u8 parent_init = unsafe_position<u8>(unsafe_address(address_bits(input.parent_init) + index));
        unsafe_position<u32>(unsafe_address(address_bits(input.out_words) + slot * 4u64)) = parent_word;
        unsafe_position<u8>(unsafe_address(address_bits(input.out_init) + slot)) = parent_init | field_init;
        unsafe_position<usize>(unsafe_address(address_bits(input.out_sources) + slot * 8u64)) = index;
        slot += 1u64;
    }
    return input.selected_writable != 0 && input.parent_writable != 0
        ? OriginProjectionResult::Writable : OriginProjectionResult::ReadOnly;
}
AddressPositionResult impl_address_position_at(u32 word, PartSlice parts, address initialized,
    u32 stored, u32 pending, AddressPositionRoot root, address sources,
    cfn<u32,address> possible, address context, cfn<u32,address,address,usize,u32> resolve) on cpu
    requires nonzero(possible) requires nonzero(resolve) {
    let slot = find_address_component(word, parts);
    if (slot == parts.count) { return AddressPositionResult(AddressPositionResultKind::Missing, 0u64); }
    if (stored != 0) {
        return AddressPositionResult(AddressPositionResultKind::Stored, slot);
    }
    if (root != AddressPositionRoot::Dataset && unsafe_position<u8>(unsafe_address(address_bits(initialized) + slot)) != u8(0)) {
        return AddressPositionResult(AddressPositionResultKind::Initialized, slot);
    }
    if (root == AddressPositionRoot::Other || sources == address()) {
        return AddressPositionResult(AddressPositionResultKind::Missing, 0u64);
    }

    let group = unsafe_position<BorrowEdgeGroup>(sources);
    FactCursor cursor = ordered_tree_cursor(group.tree, group.stride);
    u32 agreed = 0;
    while (true) {
        address edge = ordered_tree_step(group.tree, group.stride, address_of(cursor), 0);
        if (edge == address()) { break; }
        if (possible(borrow_edge_condition(group, edge)) == 0) { continue; }
        if (resolve(context, edge, slot, agreed) == 0) {
            return AddressPositionResult(AddressPositionResultKind::Missing, 0u64);
        }
        agreed = 1;
    }
    if (root == AddressPositionRoot::Dataset && pending != 0) {
        return AddressPositionResult(AddressPositionResultKind::Missing, 0u64);
    }
    return agreed != 0
        ? AddressPositionResult(AddressPositionResultKind::Resolved, slot)
        : AddressPositionResult(AddressPositionResultKind::Missing, 0u64);
}
ContentWriteCoverage impl_classify_content_write(ContentStorageKind storage, u32 has_position,
    address context, cfn<u32,address,u32> probe) on cpu requires nonzero(probe) {
    let indexed = storage == ContentStorageKind::Indexed;
    let same = indexed ? probe(context, 0) != 0 : storage == ContentStorageKind::Direct;
    if (same && probe(context, 1) != 0) { return ContentWriteCoverage::Complete; }
    if (has_position == 0) { return ContentWriteCoverage::Disjoint; }
    if (!indexed && probe(context, 2) != 0) { return ContentWriteCoverage::Complete; }
    return probe(context, 3) != 0 ? ContentWriteCoverage::Partial : ContentWriteCoverage::Disjoint;
}
u32 impl_borrowed_address_positions(usize fields, BorrowEdgeGroup sources,
    cfn<AddressSourceInfo,address,address> inspect, cfn<u32,address> possible,
    address context, cfn<u32,address,address,usize,u32> field) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect)
    requires nonzero(possible) requires nonzero(field) {
    usize remaining = fields;
    u32 retain = 0;
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (remaining != 0u64) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { break; }
        if (possible(borrow_edge_condition(sources, edge)) == 0) { continue; }
        if (inspect(edge, address()).tag != AddressSourceTag::Position) {
            return 0;
        }
        usize at = 0u64;
        while (at < fields) {
            if (field(context, edge, at, retain == 0 ? 1 : 0) == 0) { remaining -= 1u64; }
            at += 1u64;
        }
        retain = 1;
    }
    return retain;
}
u32 impl_address_layout_valid(BorrowEdgeGroup sources, address base,
    cfn<AddressSourceInfo,address,address> inspect,
    cfn<u32,address> validate) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect) requires nonzero(validate) {
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return 1; }
        let info = inspect(edge, base);
        if (info.tag == AddressSourceTag::External || info.tag == AddressSourceTag::Symbolic ||
            info.tag == AddressSourceTag::Trusted || info.tag == AddressSourceTag::Inactive) { continue; }
        if ((info.tag == AddressSourceTag::Position && info.same_layout != 0) ||
            info.tag == AddressSourceTag::Relation) {
            if (validate(edge) == 0) { return 0; }
            continue;
        }
        return 0;
    }
}
AddressOriginResult impl_query_address_origin(AddressOriginRoot root, AddressOriginQuery query,
    address sources, address path,
    cfn<AddressSourceInfo,address,address> inspect, cfn<u32,address,address> check) on cpu
    requires nonzero(inspect) requires nonzero(check) {
    if (query == AddressOriginQuery::Storage) {
        if (root == AddressOriginRoot::External) { return AddressOriginResult::False; }
        if (root != AddressOriginRoot::Derived) { return AddressOriginResult::CheckPossible; }
    } else if (root != AddressOriginRoot::Derived && root != AddressOriginRoot::Dataset) {
        return AddressOriginResult::False;
    }
    if (sources == address()) { return AddressOriginResult::False; }
    let group = unsafe_position<BorrowEdgeGroup>(sources);
    FactCursor cursor = ordered_tree_cursor(group.tree, group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree, group.stride, address_of(cursor), 0);
        if (edge == address()) { return AddressOriginResult::False; }
        let tag = inspect(edge, address()).tag;
        if (tag == AddressSourceTag::Position) {
            if (path != address()) {
                address when_slot = borrow_edge_condition(group, edge);
                address combined = combine_clause_both(unsafe_position<address>(path), unsafe_position<address>(when_slot));
                let found = check(edge, address_of(combined));
                clause_release(combined);
                if (found != 0) { return AddressOriginResult::True; }
            } else if (check(edge, address()) != 0) {
                return AddressOriginResult::True;
            }
        } else if (query == AddressOriginQuery::Symbolic) {
            if (tag == AddressSourceTag::Symbolic) { return AddressOriginResult::True; }
            if (tag == AddressSourceTag::Relation && check(edge, address()) != 0) { return AddressOriginResult::True; }
        }
    }
}
void impl_collect_address_elements(BorrowEdgeGroup sources, address context,
    cfn<AddressSourceInfo,address,address> inspect_source,
    cfn<AddressElementOrigin,address> inspect, cfn<u32,address> possible,
    cfn<void,address,AddressElementKind,address,address,address,u32,u32> emit) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect_source) requires nonzero(inspect)
    requires nonzero(possible) requires nonzero(emit) {
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return; }
        let info = inspect_source(edge, address());
        if (info.tag != AddressSourceTag::Position || info.writable == 0) { continue; }
        address when_slot = borrow_edge_condition(sources, edge);
        if (possible(when_slot) == 0) { continue; }
        let origin = inspect(edge);
        if (origin.kind == AddressElementKind::Ignore) { continue; }
        u32 low = origin.constant != 0 ? origin.index : 0;
        u32 high = origin.constant != 0 ? origin.index : 0xffffffff;
        emit(context, origin.kind, origin.resource, when_slot, origin.operand, low, high);
    }
}
OriginBindPlan impl_bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode) on cpu {
    if (root == AddressOriginRoot::Stored) { return OriginBindPlan(0, 0, 0, 0, 0, 0); }
    if (root == AddressOriginRoot::Parameter) {
        if (mode == AddressOriginBindingMode::Outputs) { return OriginBindPlan(0, 0, 0, 0, 0, 0); }
        return OriginBindPlan(1, u32(mode == AddressOriginBindingMode::Call), 0, 0, 1, 0);
    }
    u32 bind_external = u32(root == AddressOriginRoot::External);
    u32 bind_borrow = u32(bind_external == 0 && (root != AddressOriginRoot::Dataset || mode != AddressOriginBindingMode::Substitute));
    u32 clear_positions = u32(mode == AddressOriginBindingMode::Call);
    u32 bind_index = u32(root == AddressOriginRoot::Dataset || root == AddressOriginRoot::Resource);
    return OriginBindPlan(0, 0, bind_borrow, bind_external, clear_positions, bind_index);
}
address impl_bind_address_identity_values(address original, address output,
    AddressOriginBindingMode mode, address context,
    cfn<address,address,address> bound_address,
    cfn<AddressIdentitySources,address,address> sources) on cpu
    requires nonzero(bound_address) requires nonzero(sources) {
    let count = unsafe_position<OrderedTree>(original).count;
    if (mode != AddressOriginBindingMode::Outputs) {
        usize slot = 0u64;
        while (slot < count) {
            let bound = bound_address(context, origin_list_entry(original, slot));
            if (bound != address()) { return bound; }
            slot += 1u64;
        }
    }
    usize slot = 0u64;
    while (slot < count) {
        let original_id = origin_list_entry(original, slot);
        let found = sources(context, original_id);
        if (found.count != 0u64) {
            let width = mode == AddressOriginBindingMode::Substitute ? found.count : 1u64;
            origin_list_append(output, found.records, width);
        } else if (mode == AddressOriginBindingMode::Outputs ||
                   (mode == AddressOriginBindingMode::Substitute && found.present == 0)) {
            origin_list_append(output, original_id, 1u64);
        }
        slot += 1u64;
    }
    return address();
}
void impl_join_address_identities(usize width, u32 conditional, address context,
    cfn<u32,address,usize> classify,
    cfn<void,address,usize,AddressJoinAction> emit) on cpu
    requires nonzero(classify) requires nonzero(emit) {
    usize component = 0u64;
    while (component < width) {
        u32 flags = classify(context, component);
        AddressJoinAction action = AddressJoinAction::Keep;
        if ((flags & 1) == 0) {
            if ((flags & 2) == 0) { action = AddressJoinAction::Unknown; }
            else if (conditional != 0) { action = AddressJoinAction::Conditional; }
            else { action = AddressJoinAction::Union; }
        }
        emit(context, component, action);
        component += 1u64;
    }
}
AddressViolation impl_validate_address_requirements(
    BorrowEdgeGroup sources, u32 req_writable, u32 req_initialized, u32 req_atomic,
    address layout, address call_path,
    cfn<AddressOriginInfo,address,address> inspect,
    cfn<u32,address,address> blink_storage,
    cfn<u32,address> initialized,
    cfn<u32,address> query) on cpu
    requires nonzero(sources.stride)
    requires nonzero(inspect) requires nonzero(blink_storage)
    requires nonzero(initialized) requires nonzero(query)
{
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return AddressViolation::None; }
        let info = inspect(edge, layout);
        if (info.origin == address()) { continue; }
        address when_slot = borrow_edge_condition(sources, edge);
        AddressViolation failure = AddressViolation::None;
        if (info.valid_layout == 0) { failure = AddressViolation::Layout; }
        else if (req_atomic != 0 && blink_storage(info.origin, when_slot) != 0) { failure = AddressViolation::Atomic; }
        else if (req_writable != 0 && info.writable == 0) { failure = AddressViolation::ReadOnly; }
        else if (req_initialized != 0 && initialized(info.origin) == 0) { failure = AddressViolation::Uninitialized; }
        if (failure == AddressViolation::None || clause_possible(when_slot, query) == 0) { continue; }
        if (call_path != address() && clause_possible(call_path, query) == 0) {
            return AddressViolation::Inactive;
        }
        return failure;
    }
}
AddressTailResult impl_address_tail(PartSlice parts, u32 size, u32 first, address out_indices, address out_offsets) on cpu {
    usize i = 0u64;
    usize written = 0u64;
    while (i < parts.count) {
        u32 at = part_word(parts, i);
        if (at >= first) {
            unsafe_position<usize>(unsafe_address(address_bits(out_indices) + written * 8u64)) = i;
            unsafe_position<u32>(unsafe_address(address_bits(out_offsets) + written * 4u64)) = at - first;
            written += 1u64;
        }
        i += 1u64;
    }
    return AddressTailResult(size - first, written);
}
ExternalPositionStep impl_external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){if(facts.cpu==0){return ExternalPositionStep(c,ExternalPositionNeed::BadTarget);}if(facts.explicit_type==0||facts.arguments!=1u64){return ExternalPositionStep(c,ExternalPositionNeed::BadArguments);}if(facts.explicit_type==2){return ExternalPositionStep(c,ExternalPositionNeed::Owned);}c.phase=1;return ExternalPositionStep(c,ExternalPositionNeed::Type);}
 if(c.phase==1){if(facts.owns!=0){return ExternalPositionStep(c,ExternalPositionNeed::Owned);}if(facts.views!=0||facts.empty!=0){return ExternalPositionStep(c,ExternalPositionNeed::BadLayout);}c.phase=2;return ExternalPositionStep(c,ExternalPositionNeed::Argument);}
 if(c.phase==2){if(facts.present==0){return ExternalPositionStep(c,ExternalPositionNeed::Empty);}c.phase=3;return ExternalPositionStep(c,ExternalPositionNeed::RequireAddress);}
 if(c.phase==3){c.phase=4;return ExternalPositionStep(c,ExternalPositionNeed::Borrow);}
 if(c.phase==4){c.phase=5;return ExternalPositionStep(c,ExternalPositionNeed::Requirement);}
 if(c.phase==5){c.phase=6;return ExternalPositionStep(c,ExternalPositionNeed::BorrowKind);}
 if(c.phase==6){c.phase=7;return ExternalPositionStep(c,ExternalPositionNeed::Identity);}
 if(c.phase==7){if(facts.identity!=0){c.phase=10;return ExternalPositionStep(c,ExternalPositionNeed::Reword);}c.phase=8;return ExternalPositionStep(c,ExternalPositionNeed::KnownBits);}
 if(c.phase==8){c.phase=9;return ExternalPositionStep(c,facts.constant!=0?ExternalPositionNeed::ConstantIdentity:ExternalPositionNeed::DynamicIdentity);}
 if(c.phase==9){c.phase=10;return ExternalPositionStep(c,ExternalPositionNeed::Reword);}
 if(c.phase==10){c.phase=11;return ExternalPositionStep(c,ExternalPositionNeed::Low);}
 if(c.phase==11){c.phase=12;return ExternalPositionStep(c,ExternalPositionNeed::High);}
 return ExternalPositionStep(c,facts.external!=0?ExternalPositionNeed::ReadyExternal:ExternalPositionNeed::ReadyBorrowed);
}
u32 impl_data_external_sources(u32 pending, BorrowEdgeGroup sources,
    cfn<AddressSourceInfo,address,address> inspect) on cpu
    requires nonzero(sources.stride) requires nonzero(inspect) {
    if (pending != 0) { return 0; }
    FactCursor cursor = ordered_tree_cursor(sources.tree, sources.stride);
    u32 seen = 0;
    while (true) {
        address edge = ordered_tree_step(sources.tree, sources.stride, address_of(cursor), 0);
        if (edge == address()) { return seen; }
        if (inspect(edge, address()).tag != AddressSourceTag::External) { return 0; }
        seen = 1;
    }
}
