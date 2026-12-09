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
usize find_address_component(u32 word, usize parts, address context,
    cfn<u32,address,usize> ensures memory(read) offset) on cpu requires nonzero(offset) {
    usize index = 0u64;
    while (index < parts && offset(context, index) != word) { index += 1u64; }
    return index;
}
OriginProjectionResult impl_project_address_origin(usize selected, usize parent,
    u32 selected_writable, u32 parent_writable, OriginProjectionHost host) on cpu
    requires nonzero(host.selected) requires nonzero(host.parent_offset)
    requires nonzero(host.parent) requires nonzero(host.emit) {
    usize slot = 0u64;
    while (slot < selected) {
        let field = host.selected(host.context, slot);
        let index = find_address_component(field.word, parent, host.context, host.parent_offset);
        if (index == parent) { return OriginProjectionResult::Missing; }
        let candidate = host.parent(host.context, index);
        host.emit(host.context, index, candidate.word, candidate.initialized | field.initialized);
        slot += 1u64;
    }
    return selected_writable != 0 && parent_writable != 0
        ? OriginProjectionResult::Writable : OriginProjectionResult::ReadOnly;
}
u32 impl_address_position_at(u32 word, usize parts, u32 stored, AddressPositionRoot root,
    AddressPositionHost host) on cpu requires nonzero(host.offset) requires nonzero(host.initialized)
    requires nonzero(host.emit) requires nonzero(host.next) requires nonzero(host.resolve)
    requires nonzero(host.same) requires nonzero(host.accept) requires nonzero(host.pending) {
    let slot = find_address_component(word, parts, host.context, host.offset);
    if (slot == parts) { return 0; }
    if (stored != 0) {
        host.emit(host.context, slot, AddressPositionValue::Stored);
        return 1;
    }
    if (root != AddressPositionRoot::Dataset && host.initialized(host.context, slot) != 0) {
        host.emit(host.context, slot, AddressPositionValue::Initialized);
        return 1;
    }
    if (root == AddressPositionRoot::Other) { return 0; }

    u32 agreed = 0;
    while (true) {
        let source = host.next(host.context);
        if (source.kind == AddressSourceKind::End) { break; }
        if (source.possible == 0) { continue; }
        if (source.kind != AddressSourceKind::Position || host.resolve(host.context, slot) == 0) { return 0; }
        if (agreed != 0 && host.same(host.context) == 0) { return 0; }
        host.accept(host.context);
        agreed = 1;
    }
    if (root == AddressPositionRoot::Dataset && host.pending(host.context) != 0) { return 0; }
    return agreed;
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
void impl_borrowed_address_positions(usize fields, BorrowedPositionHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.remember) requires nonzero(host.compare)
    requires nonzero(host.forget) requires nonzero(host.publish) {
    usize remaining = fields;
    u32 retain = 0;
    while (remaining != 0u64) {
        let source = host.next(host.context);
        if (source.kind == AddressSourceKind::End) { break; }
        if (source.possible == 0) { continue; }
        if (source.kind != AddressSourceKind::Position) {
            retain = 0;
            break;
        }
        usize field = 0u64;
        while (field < fields) {
            if (retain == 0) {
                if (host.remember(host.context, field) == 0) { remaining -= 1u64; }
            } else if (host.compare(host.context, field) == BorrowedPositionMatch::Different) {
                host.forget(host.context, field);
                remaining -= 1u64;
            }
            field += 1u64;
        }
        retain = 1;
    }
    usize field = 0u64;
    while (field < fields) {
        host.publish(host.context, field, retain);
        field += 1u64;
    }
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
u32 impl_query_address_origin(AddressOriginRoot root, AddressOriginQuery query, AddressOriginHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.follow)
    requires nonzero(host.symbolic_relation) requires nonzero(host.possible) {
    if (query == AddressOriginQuery::Storage) {
        if (root == AddressOriginRoot::External) { return 0; }
        if (root != AddressOriginRoot::Derived) { return host.possible(host.context); }
    } else if (root != AddressOriginRoot::Derived && root != AddressOriginRoot::Dataset) {
        return 0;
    }
    while (true) {
        let source = host.next(host.context);
        if (source == AddressOriginSource::End) { return 0; }
        if (source == AddressOriginSource::Position) {
            if (host.follow(host.context) != 0) { return 1; }
        } else if (query == AddressOriginQuery::Symbolic) {
            if (source == AddressOriginSource::Symbolic) { return 1; }
            if (source == AddressOriginSource::Relation && host.symbolic_relation(host.context) != 0) { return 1; }
        }
    }
}
void impl_bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode, AddressOriginBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.unresolved_parameter)
    requires nonzero(host.bind_borrow) requires nonzero(host.external)
    requires nonzero(host.clear_positions) requires nonzero(host.index) requires nonzero(host.unresolved_index) {
    if (root == AddressOriginRoot::Stored) { return; }
    if (root == AddressOriginRoot::Parameter) {
        if (mode == AddressOriginBindingMode::Outputs) { return; }
        if (host.parameter(host.context) != 0) {
            host.clear_positions(host.context);
        } else if (mode == AddressOriginBindingMode::Call) {
            host.unresolved_parameter(host.context);
            host.clear_positions(host.context);
        }
        return;
    }
    if (root == AddressOriginRoot::External) {
        host.external(host.context);
    } else if (root != AddressOriginRoot::Dataset || mode != AddressOriginBindingMode::Substitute) {
        host.bind_borrow(host.context);
    }
    if (mode == AddressOriginBindingMode::Call) { host.clear_positions(host.context); }
    if (root == AddressOriginRoot::Dataset || root == AddressOriginRoot::Resource) {
        if (host.index(host.context) == 0) { host.unresolved_index(host.context); }
    }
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
void impl_bind_external_address_storage(AddressStorageHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.local) requires nonzero(host.emit) {
    while (true) {
        let source = host.next(host.context);
        if (source == AddressSourceKind::End) { return; }
        let external = source == AddressSourceKind::Position && host.local(host.context) != 0;
        host.emit(host.context, external ? 1 : 0);
    }
}
void impl_join_address_identities(usize width, usize left, usize right, u32 conditional, AddressJoinHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.inspect) requires nonzero(host.emit) {
    if (width == 0u64 || (left == 0u64 && right == 0u64)) { return; }
    host.reserve(host.context, width);
    usize component = 0u64;
    while (component < width) {
        let entry = host.inspect(host.context, component);
        AddressJoinAction action = AddressJoinAction::Keep;
        if (entry.equal == 0) {
            if (entry.storage == 0) { action = AddressJoinAction::Unknown; }
            else if (conditional != 0) { action = AddressJoinAction::Conditional; }
            else { action = AddressJoinAction::Union; }
        }
        host.emit(host.context, component, action);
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
u32 impl_address_tail(address context,u64 count,u32 size,u32 first,AddressTailHost host) on cpu
 requires nonzero(host.offset) requires nonzero(host.append) {
 u64 i=0u64;while(i<count){u32 at=host.offset(context,i);if(at>=first){host.append(context,i,at-first);}i+=1u64;}return size-first;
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
