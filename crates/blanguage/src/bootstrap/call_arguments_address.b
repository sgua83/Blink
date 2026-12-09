module bootstrap.call_arguments_address;
import bootstrap.proof_origins;
import bootstrap.ordered_tree;

u32 impl_walk_address_sources(u32 unavailable, AddressSourceWalk walk, AddressSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.projection) {
    if (unavailable != 0) { return 0; }
    while (true) {
        let entry = host.next(host.context);
        if (entry.kind == AddressSourceKind::End) { return 1; }
        if (entry.possible == 0) { continue; }
        if (entry.kind == AddressSourceKind::Position) {
            if (host.projection(host.context) == 0) { return 0; }
        } else if (walk != AddressSourceWalk::Write || entry.kind != AddressSourceKind::Inactive) {
            return 0;
        }
    }
}
void impl_normalize_address_origin(u32 derived, u32 pending, OriginNormalizationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) {
    if (derived == 0) {
        host.emit(host.context, OriginSourceAction::Direct);
        return;
    }
    while (true) {
        let source = host.next(host.context);
        if (source.kind == OriginSourceKind::End) { break; }
        OriginSourceAction action = OriginSourceAction::Retain;
        if (source.kind == OriginSourceKind::Position && source.layout_matches != 0) {
            action = OriginSourceAction::Project;
        } else if (source.kind == OriginSourceKind::Inactive) {
            action = OriginSourceAction::Inactive;
        } else if (source.kind == OriginSourceKind::External) {
            action = OriginSourceAction::External;
        }
        host.emit(host.context, action);
    }
    if (pending != 0) { host.emit(host.context, OriginSourceAction::Pending); }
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
    u32 stored, u32 pending, AddressPositionRoot root, address context,
    cfn<AddressSourceEntry,address> next, cfn<u32,address,usize,u32> resolve) on cpu
    requires nonzero(next) requires nonzero(resolve) {
    let slot = find_address_component(word, parts);
    if (slot == parts.count) { return AddressPositionResult(AddressPositionResultKind::Missing, 0u64); }
    if (stored != 0) {
        return AddressPositionResult(AddressPositionResultKind::Stored, slot);
    }
    if (root != AddressPositionRoot::Dataset && unsafe_position<u8>(unsafe_address(address_bits(initialized) + slot)) != u8(0)) {
        return AddressPositionResult(AddressPositionResultKind::Initialized, slot);
    }
    if (root == AddressPositionRoot::Other) { return AddressPositionResult(AddressPositionResultKind::Missing, 0u64); }

    u32 agreed = 0;
    while (true) {
        let source = next(context);
        if (source.kind == AddressSourceKind::End) { break; }
        if (source.possible == 0) { continue; }
        if (source.kind != AddressSourceKind::Position || resolve(context, slot, agreed) == 0) {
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
    ContentWriteHost host) on cpu requires nonzero(host.same_index) requires nonzero(host.same_word)
    requires nonzero(host.same_position) requires nonzero(host.may_write) {
    let indexed = storage == ContentStorageKind::Indexed;
    let same = indexed ? host.same_index(host.context) != 0 : storage == ContentStorageKind::Direct;
    if (same && host.same_word(host.context) != 0) { return ContentWriteCoverage::Complete; }
    if (has_position == 0) { return ContentWriteCoverage::Disjoint; }
    if (!indexed && host.same_position(host.context) != 0) { return ContentWriteCoverage::Complete; }
    return host.may_write(host.context) != 0 ? ContentWriteCoverage::Partial : ContentWriteCoverage::Disjoint;
}
u32 impl_borrowed_address_positions(usize fields, address context,
    cfn<AddressSourceEntry,address> next, cfn<u32,address,usize,u32> field) on cpu
    requires nonzero(next) requires nonzero(field) {
    usize remaining = fields;
    u32 retain = 0;
    while (remaining != 0u64) {
        let source = next(context);
        if (source.kind == AddressSourceKind::End) { break; }
        if (source.possible == 0) { continue; }
        if (source.kind != AddressSourceKind::Position) {
            return 0;
        }
        usize at = 0u64;
        while (at < fields) {
            if (field(context, at, retain == 0 ? 1 : 0) == 0) { remaining -= 1u64; }
            at += 1u64;
        }
        retain = 1;
    }
    return retain;
}
u32 impl_address_layout_valid(AddressLayoutHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.validate) {
    while (true) {
        let source = host.next(host.context);
        if (source.kind == AddressLayoutKind::End) { return 1; }
        if (source.kind == AddressLayoutKind::Trusted) { continue; }
        if (source.kind == AddressLayoutKind::Unknown) { return 0; }
        if (source.kind == AddressLayoutKind::Parent && source.fits == 0) { return 0; }
        if (host.validate(host.context) == 0) { return 0; }
    }
}
AddressOriginResult impl_query_address_origin(AddressOriginRoot root, AddressOriginQuery query,
    address context, cfn<AddressOriginSource,address> next, cfn<u32,address> check) on cpu
    requires nonzero(next) requires nonzero(check) {
    if (query == AddressOriginQuery::Storage) {
        if (root == AddressOriginRoot::External) { return AddressOriginResult::False; }
        if (root != AddressOriginRoot::Derived) { return AddressOriginResult::CheckPossible; }
    } else if (root != AddressOriginRoot::Derived && root != AddressOriginRoot::Dataset) {
        return AddressOriginResult::False;
    }
    while (true) {
        let source = next(context);
        if (source == AddressOriginSource::End) { return AddressOriginResult::False; }
        if (source == AddressOriginSource::Position) {
            if (check(context) != 0) { return AddressOriginResult::True; }
        } else if (query == AddressOriginQuery::Symbolic) {
            if (source == AddressOriginSource::Symbolic) { return AddressOriginResult::True; }
            if (source == AddressOriginSource::Relation && check(context) != 0) { return AddressOriginResult::True; }
        }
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
address impl_bind_address_identity_values(address original,address output,
    AddressOriginBindingMode mode, AddressIdentityHost host) on cpu
    requires nonzero(host.bound_address) requires nonzero(host.sources) {
    let count = unsafe_position<OrderedTree>(original).count;
    if (mode != AddressOriginBindingMode::Outputs) {
        usize slot = 0u64;
        while (slot < count) {
            let bound = host.bound_address(host.context, origin_list_entry(original, slot));
            if (bound != address()) { return bound; }
            slot += 1u64;
        }
    }
    usize slot = 0u64;
    while (slot < count) {
        let original_id = origin_list_entry(original, slot);
        let sources = host.sources(host.context, original_id);
        if (sources.count != 0u64) {
            let width = mode == AddressOriginBindingMode::Substitute ? sources.count : 1u64;
            origin_list_append(output, sources.records, width);
        } else if (mode == AddressOriginBindingMode::Outputs ||
                   (mode == AddressOriginBindingMode::Substitute && sources.present == 0)) {
            origin_list_append(output, original_id, 1u64);
        }
        slot += 1u64;
    }
    return address();
}
void impl_bind_external_address_storage(address context,
    cfn<u32,address> next, cfn<void,address,u32> emit) on cpu
    requires nonzero(next) requires nonzero(emit) {
    while (true) {
        u32 source = next(context);
        if (source == 0) { return; }
        emit(context, source == 1 ? 1 : 0);
    }
}
void impl_join_address_identities(usize width, usize left, usize right, u32 conditional, address context,
    cfn<AddressJoinEntry,address,usize> inspect, cfn<void,address,usize,AddressJoinAction> emit) on cpu
    requires nonzero(inspect) requires nonzero(emit) {
    if (width == 0u64 || (left == 0u64 && right == 0u64)) { return; }
    usize component = 0u64;
    while (component < width) {
        let entry = inspect(context, component);
        AddressJoinAction action = AddressJoinAction::Keep;
        if (entry.equal == 0) {
            if (entry.storage == 0) { action = AddressJoinAction::Unknown; }
            else if (conditional != 0) { action = AddressJoinAction::Conditional; }
            else { action = AddressJoinAction::Union; }
        }
        emit(context, component, action);
        component += 1u64;
    }
}
void impl_join_borrow_components(usize width, u32 conditional, BorrowJoinHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.branch_paths) requires nonzero(host.restrict_left)
    requires nonzero(host.merge_right) requires nonzero(host.union_right) {
    usize component = 0u64;
    if (conditional == 0) {
        while (component < width) {
            host.union_right(host.context, component);
            component += 1u64;
        }
        return;
    }
    bool prepared = false;
    while (component < width) {
        if (host.equal(host.context, component) == 0) {
            if (!prepared) {
                host.branch_paths(host.context);
                prepared = true;
            }
            host.restrict_left(host.context, component);
            host.merge_right(host.context, component);
        }
        component += 1u64;
    }
}
AddressViolation impl_validate_address_requirements(AddressRequirements required, AddressRequirementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.valid_layout) requires nonzero(host.blink_storage)
    requires nonzero(host.writable) requires nonzero(host.initialized) requires nonzero(host.possible)
    requires nonzero(host.applies) {
    while (true) {
        let source = host.next(host.context);
        if (source == AddressSourceKind::End) { return AddressViolation::None; }
        if (source != AddressSourceKind::Position) { continue; }
        AddressViolation failure = AddressViolation::None;
        if (host.valid_layout(host.context) == 0) { failure = AddressViolation::Layout; }
        else if (required.atomic != 0 && host.blink_storage(host.context) != 0) { failure = AddressViolation::Atomic; }
        else if (required.writable != 0 && host.writable(host.context) == 0) { failure = AddressViolation::ReadOnly; }
        else if (required.initialized != 0 && host.initialized(host.context) == 0) { failure = AddressViolation::Uninitialized; }
        if (failure == AddressViolation::None || host.possible(host.context) == 0) { continue; }
        return host.applies(host.context) != 0 ? failure : AddressViolation::Inactive;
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
u32 impl_data_external_sources(u32 pending,address context,cfn<u32,address> next) on cpu requires nonzero(next) {
 if(pending!=0){return 0;}u32 source=next(context);if(source==0){return 0;}
 while(source!=0){if(source!=1){return 0;}source=next(context);}return 1;
}
