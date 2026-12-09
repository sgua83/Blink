module bootstrap.ownership_path;
import blink.windows.native_rows;
import bootstrap.clause_storage;
import bootstrap.condition_order;
import bootstrap.type_layout;
import bootstrap.ownership_position;

struct ResidencyHeader { u32 tag; u32 pad; };
struct ResidencySelectedLayout { u32 tag; u32 pad; address condition; address yes; address no; };
struct BoxedPayloadLayout { u32 tag; u32 pad; address payload; };
struct ResidencyNode { ResidencyBranch branch; address origins; };
enum ResidencyOriginTag:u32 { Cpu=0; Gpu=1; Input=2; Output=3; TaskTransfer=4; };
enum ReturnedTag:u32 { Unit=0; Value=1; Dataset=2; OwnedValue=3; };

ResidencyBranch residency_branch(address value) on cpu {
    let selected = unsafe_position<ResidencySelectedLayout>(value);
    if (selected.tag == 2) {
        return ResidencyBranch(selected.condition, selected.yes, selected.no);
    }
    return ResidencyBranch(address(), address(), address());
}

ResidencyNode residency_node(address value) on cpu {
    let selected = unsafe_position<ResidencySelectedLayout>(value);
    if (selected.tag == 2) {
        return ResidencyNode(ResidencyBranch(selected.condition, selected.yes, selected.no), address());
    }
    if (selected.tag == 1) {
        return ResidencyNode(ResidencyBranch(address(), address(), address()),
            unsafe_address(address_bits(value) + size_of<ResidencyHeader>()));
    }
    return ResidencyNode(ResidencyBranch(address(), address(), address()), address());
}

address origin_payload(address origin) on cpu {
    return unsafe_address(address_bits(origin) + size_of<ResidencyHeader>());
}

address element_known(address data, usize elements_offset) on cpu {
    let elements = unsafe_position<BoxedPayloadLayout>(unsafe_address(address_bits(data) + elements_offset));
    return elements.tag == 1 ? elements.payload : address();
}

address condition_case_slot(address when, u32 truth) on cpu {
    return truth != 0 ? unsafe_address(address_bits(when) + size_of<address>()) : when;
}

address assume_condition_clause(address condition, address path, u32 truth) on cpu {
    return combine_clause_both(unsafe_position<address>(path),
        unsafe_position<address>(condition_case_slot(condition, truth)));
}

ConditionOrderRoots condition_roots(address when) on cpu {
    return ConditionOrderRoots(condition_case_slot(when, 0), condition_case_slot(when, 1));
}

bool condition_exclusive(address when, cfn<u32,address> possible) on cpu requires nonzero(possible) {
    let both = combine_clause_both(unsafe_position<address>(condition_case_slot(when, 0)),
        unsafe_position<address>(condition_case_slot(when, 1)));
    let result = possible(address_of(both)) == 0;
    clause_release(both);
    return result;
}

address input_path_part(ResidencyInputPath path, usize index) on cpu {
    return unsafe_address(address_bits(path.parts) + index * path.stride);
}

extern "C" usize residency_input_depth(ResidencyInputPath path) on cpu {
    usize count = 0u64;
    usize index = 0u64;
    while (index < path.count) {
        if (unsafe_position<ResidencyInputPart>(input_path_part(path, index)) != ResidencyInputPart::Field) {
            count += 1u64;
        }
        index += 1u64;
    }
    return count;
}

extern "C" usize project_residency_input(ResidencyInputPath path, ResidencyInputMode mode, usize base,
    address output, cfn<void,address,usize,address,ResidencyInputWrite,usize> emit) on cpu
    requires nonzero(emit) {
    usize index = path.count;
    usize ordinal = base;
    // Number logical elements from the leaf; fields never consume an ordinal.
    while (index != 0u64) {
        index -= 1u64;
        address part = input_path_part(path, index);
        ResidencyInputPart kind = unsafe_position<ResidencyInputPart>(part);
        ResidencyInputWrite action = ResidencyInputWrite::Original;
        if (kind != ResidencyInputPart::Field) {
            if (mode == ResidencyInputMode::Family) { action = ResidencyInputWrite::Family; }
            if (mode == ResidencyInputMode::FamilyModel || kind == ResidencyInputPart::Family &&
                (mode == ResidencyInputMode::Model || mode == ResidencyInputMode::ScopedModel)) {
                action = ResidencyInputWrite::Model;
            }
        }
        emit(output, index, part, action, ordinal);
        if (kind != ResidencyInputPart::Field &&
            (mode != ResidencyInputMode::ScopedModel || kind == ResidencyInputPart::Family)) {
            ordinal += 1u64;
        }
    }
    return ordinal - base;
}

extern "C" void select_residency_input(ResidencyInputPath path, address output,
    cfn<void,address,address,usize> emit) on cpu requires nonzero(emit) {
    usize index = path.count;
    usize ordinal = 0u64;
    while (index != 0u64) {
        index -= 1u64;
        address part = input_path_part(path, index);
        if (unsafe_position<ResidencyInputPart>(part) != ResidencyInputPart::Field) {
            emit(output, part, ordinal);
            ordinal += 1u64;
        }
    }
}

// The native Ownership value starts with its shared C u32 discriminant.
extern "C" u32 ownership_kind(address value) on cpu {return unsafe_position<u32>(value);}

extern "C" u32 ownership(u32 kind,u32 truth) on cpu {
    if(kind==3 && truth!=2){return truth!=0 ? 1 : 0;}
    return kind;
}

extern "C" u32 possible(u32 truth) on cpu {return truth!=0 ? 1 : 0;}

extern "C" void resolve_path_residency(address context,address value,address output,PathResidencyHost host) on cpu
    requires nonzero(host.branch) requires nonzero(host.truth)
    requires nonzero(host.copy) requires nonzero(host.join) {
    address node=value;
    while(true){
        let branch=host.branch(node);
        if(branch.condition==address()){
            host.copy(node,output);
            return;
        }
        let result=host.truth(context,branch.condition);
        if(result==2){
            resolve_path_residency(context,branch.yes,output,host);
            host.join(context,output,branch);
            return;
        }
        node=result==1 ? branch.yes : branch.no;
    }
}

extern "C" void resolve_path_model(address context,address value,PathModelHost host) on cpu
    requires nonzero(host.refine) requires nonzero(host.child) {
    let children=host.refine(context,value);
    usize index=0u64;
    while(index<children){
        let child=host.child(value,index);
        if(child!=address()){resolve_path_model(context,child,host);}
        index+=1u64;
    }
}

u32 metadata_available(address context,address ownership_value,u32 resolved,PathMetadataHost host) on cpu
    requires nonzero(host.resolved_kind) {
    let kind=resolved!=0 ? host.resolved_kind(context,ownership_value) : ownership_kind(ownership_value);
    return kind==1 || kind==2 ? 1 : 0;
}

extern "C" void update_path_metadata(address context,PathMetadata value,address declared,address inherited,
    u32 is_field,u32 forget,u32 resolved,PathMetadataHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.field) requires nonzero(host.child) requires nonzero(host.resolved_kind) requires nonzero(host.apply) requires nonzero(host.project) {
    if(value.kind==PathModelKind::Other){return;}
    address place=value.place;
    if(value.kind==PathModelKind::Dataset){
        if(inherited!=address()){place=inherited;}
        if(forget==0 && metadata_available(context,value.ownership,resolved,host)==0){return;}
        if(place!=address()){host.apply(context,place,forget);}
        return;
    }
    if(is_field!=0){place=inherited;}
    let ty=declared!=address() ? declared : value.ty;
    let shape=host.types.inspect(ty);
    if(shape.variants!=0u64 || shape.cleanup!=0 || shape.task!=0){
        if(forget==0 && metadata_available(context,value.ownership,resolved,host)==0){return;}
        if(place!=address()){host.apply(context,place,forget);}
        return;
    }
    let fields=shape.array!=0 ? u64(shape.count) : shape.fields;
    usize index=0u64;
    while(index<fields){
        let field=host.field(ty,index);
        if(contains(field.ty,Property::Resources,host.types)!=0){
            let child=host.child(value.node,index);
            if(place==address()){
                update_path_metadata(context,child,field.ty,address(),1,forget,resolved,host);
            }else{
                host.project(context,ty,place,field,child,forget,resolved);
            }
        }
        index+=1u64;
    }
}

extern "C" u32 path_overlaps(address changed,address value,PositionView positions,cfn<u32,address,address> contains) on cpu
    requires nonzero(contains) {
    if(contains(changed,value)!=0){return 1;}
    let node=inspect_position(value,positions);
    if(node.kind!=10){return 0;}
    usize index=0u64;
    while(index<node.count){
        if(path_overlaps(changed,position_child(value,index,positions),positions,contains)!=0){return 1;}
        index+=1u64;
    }
    return 0;
}

extern "C" u32 compare_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.project)
    requires nonzero(host.leaf) {
    if(host.possible(pair.path)==0 || address_bits(pair.left)==address_bits(pair.right)){return 1;}
    if(residency_branch(pair.left).condition!=address() ||
       residency_branch(pair.right).condition!=address()){
        return host.project(context,pair);
    }
    if(host.equivalent(pair.left,pair.right)!=0){return 1;}
    return host.leaf(context,pair);
}

u32 compare_branch(address context,address left,address right,address path,address condition,u32 truth,
    ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.project)
    requires nonzero(host.leaf) {
    let assumed = assume_condition_clause(condition, path, truth);
    let result = compare_residency(context, ResidencyPair(left, right, address_of(assumed)), host);
    clause_release(assumed);
    return result;
}

extern "C" u32 compare_projected_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.project)
    requires nonzero(host.leaf) {
    if(host.equivalent(pair.left,pair.right)!=0){return 1;}
    ResidencyBranch left=residency_branch(pair.left);
    if(left.condition!=address()){
        if(compare_branch(context,left.yes,pair.right,pair.path,left.condition,1,host)==0){return 0;}
        return compare_branch(context,left.no,pair.right,pair.path,left.condition,0,host);
    }
    ResidencyBranch right=residency_branch(pair.right);
    if(right.condition!=address()){
        if(compare_branch(context,pair.left,right.yes,pair.path,right.condition,1,host)==0){return 0;}
        return compare_branch(context,pair.left,right.no,pair.path,right.condition,0,host);
    }
    return host.leaf(context,pair);
}

struct ResidencyWalkFrame { address value; address path; u32 owned; };

extern "C" ResidencyVisitResult check_residency(address context,ResidencyVisit visit,
    cfn<u32,address> possible,
    cfn<ResidencyVisitResult,address,ResidencyVisit,address> origins) on cpu
    requires nonzero(possible) requires nonzero(origins) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(visit.value, unsafe_position<address>(visit.path), 0);
    u32 deferred = visit.deferred;
    u32 accepted = 1;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (accepted != 0 && (visit.mode == ResidencyCheckMode::Query || possible(address_of(cur.path)) != 0)) {
            let shape = residency_node(cur.value);
            if (shape.branch.condition != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(shape.branch.condition, 0)));
                address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(shape.branch.condition, 1)));
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(shape.branch.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(shape.branch.yes, yes_path, 1);
                len += 2u64;
            } else if (shape.origins != address()) {
                ResidencyVisit leaf = visit;
                leaf.value = cur.value;
                leaf.path = address_of(cur.path);
                leaf.deferred = deferred;
                let step = origins(context, leaf, shape.origins);
                deferred = step.deferred;
                if (step.accepted == 0) { accepted = 0; }
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return ResidencyVisitResult(accepted, deferred);
}

extern "C" ResidencyVisitResult check_residency_origins(address context,ResidencyVisit visit,address iterator,
    cfn<address,address> next,cfn<u32,address> overlaps,
    cfn<u32,address,address> same_input,
    cfn<u32,address,address,ResidencyTarget,address> insert) on cpu
    requires nonzero(next) requires nonzero(overlaps)
    requires nonzero(same_input) requires nonzero(insert) {
    u32 deferred=visit.deferred;
    bool query=visit.mode==ResidencyCheckMode::Query;
    address origin=next(iterator);
    if(origin==address()){
        return ResidencyVisitResult(u32(query && overlaps(visit.path)==0),deferred);
    }
    while(origin!=address()){
        let tag=unsafe_position<ResidencyOriginTag>(origin);
        u32 accepted=1;
        if(tag==ResidencyOriginTag::Cpu || tag==ResidencyOriginTag::TaskTransfer || tag==ResidencyOriginTag::Gpu){
            ResidencyTarget target=tag==ResidencyOriginTag::Gpu ? ResidencyTarget::Gpu : ResidencyTarget::Cpu;
            accepted=u32(visit.target==target || (query && overlaps(visit.path)==0));
        }else if(tag==ResidencyOriginTag::Output){
            accepted=u32(visit.mode==ResidencyCheckMode::Known || (query && overlaps(visit.path)==0));
        }else if(visit.mode==ResidencyCheckMode::Require){
            accepted=insert(context,origin_payload(origin),visit.target,visit.path);
        }else if(query){
            address input=origin_payload(origin);
            bool wanted=visit.wanted!=address();
            bool matches=wanted && same_input(visit.wanted,input)!=0;
            if((deferred==0 || matches) && (wanted || overlaps(visit.path)!=0)){
                deferred=1;
                if(matches){accepted=insert(context,input,visit.target,visit.path);}
            }
        }
        if(accepted==0){return ResidencyVisitResult(0,deferred);}
        origin=next(iterator);
    }
    return ResidencyVisitResult(1,deferred);
}

extern "C" void bind_argument(address context,u64 prefix,
    cfn<void,address> bind_root,
    cfn<ArgumentDescendant,address> next_descendant,
    cfn<u32,address,u64> declared_at,
    cfn<void,address> bind_child) on cpu
    requires nonzero(bind_root)
    requires nonzero(next_descendant)
    requires nonzero(declared_at)
    requires nonzero(bind_child) {
    bind_root(context);
    ArgumentDescendant next=next_descendant(context);
    while(next.fields!=0u64){
        if(next.bound==0){
            u64 fields=next.fields;
            while(fields>prefix && declared_at(context,fields)==0){
                fields-=1u64;
            }
            if(fields==prefix){bind_child(context);}
        }
        next=next_descendant(context);
    }
}

extern "C" void traverse_residency_query(address context,
    cfn<u32,address> consume,
    cfn<address,address> next_child,
    cfn<u32,address> leave,
    cfn<u32,address,address> project) on cpu
    requires nonzero(consume) requires nonzero(next_child)
    requires nonzero(leave) requires nonzero(project) {
    if(consume(context)==0){return;}
    while(true){
        let child=next_child(context);
        if(child==address()){
            if(leave(context)==0){return;}
        }else if(project(context,child)!=0 && consume(context)==0){
            return;
        }
    }
}

extern "C" u32 enter_residency_query_child(address context,address child,address path,
    cfn<u32,address> possible,
    cfn<u32,address,address,address> enter,
    cfn<void,address> release) on cpu
    requires nonzero(possible) requires nonzero(enter) requires nonzero(release) {
    if(possible(path)==0){
        release(path);
        return 0;
    }
    return enter(context,child,path);
}

extern "C" address infer_residency_uses(address context,
    cfn<ResidencyUseRow,address> next,
    cfn<u32,address,address,address,u32> evaluate,
    cfn<u32,address,address,address> require_at,
    cfn<u32,address,address> require_same) on cpu
    requires nonzero(next) requires nonzero(evaluate)
    requires nonzero(require_at) requires nonzero(require_same) {
    ResidencyUseRow row=next(context);
    while(row.kind!=ResidencyUseKind::End){
        if(evaluate(context,row.first,row.path,0)!=0){
            if(row.kind==ResidencyUseKind::At){
                if(require_at(context,row.path,row.target)==0){return row.original;}
            }else if(evaluate(context,row.second,row.path,1)!=0
                     && require_same(context,row.path)==0){
                return row.original;
            }
        }
        row=next(context);
    }
    return address();
}

extern "C" u32 resolve_residency_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.both)
    requires nonzero(host.origins) {
    if(host.possible(visit.path)==0){return 0;}
    return resolve_viable_source(context,visit,host);
}

extern "C" u32 resolve_viable_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.both)
    requires nonzero(host.origins) {
    if(visit.result!=address()){
        address current=visit.value;
        while(true){
            let node=residency_node(current);
            if(node.branch.condition==address()){
                if(node.origins==address()){return 0;}
                return host.origins(context,SourceVisit(current,visit.path,visit.result));
            }
            let truth=condition_truth_in(node.branch.condition,visit.path,host.possible);
            if(truth==PathTruth::Unknown){
                host.both(context,SourceVisit(current,visit.path,visit.result),node.branch);
                return 0;
            }
            current=truth==PathTruth::True ? node.branch.yes : node.branch.no;
        }
    }
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(visit.value, unsafe_position<address>(visit.path), 0);
    u32 found = 0;
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        if (found == 0 && (cur.owned == 0 || host.possible(address_of(cur.path)) != 0)) {
            let node = residency_node(cur.value);
            if (node.branch.condition != address()) {
                if (len + 2u64 > cap) {
                    cap = cap * 2u64;
                    stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
                }
                address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(node.branch.condition, 0)));
                address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(node.branch.condition, 1)));
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(node.branch.no, no_path, 1);
                unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(node.branch.yes, yes_path, 1);
                len += 2u64;
            } else if (node.origins != address()) {
                if (host.origins(context, SourceVisit(cur.value, address_of(cur.path), address())) != 0) {
                    found = 1;
                }
            }
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
    return found;
}

extern "C" u32 resolve_resource_origins(address cursor,address iterator,address result,u32 collect,
    cfn<address,address> next,
    cfn<void,address,address> append,
    cfn<u32,address,address> output) on cpu
    requires nonzero(next)
    requires nonzero(append)
    requires nonzero(output) {
    address origin=next(iterator);
    while(origin!=address()){
        if(unsafe_position<ResidencyOriginTag>(origin)==ResidencyOriginTag::Output){
            if(output(cursor,origin_payload(origin))!=0 && collect==0){return 1;}
        }else{
            if(collect==0){return 1;}
            append(result,origin);
        }
        origin=next(iterator);
    }
    return 0;
}

void walk_residency_dependency(address names,address value,
    cfn<void,address,DependencyList,address> walk) on cpu
    requires nonzero(walk) {
    let shape=residency_node(value);
    if(shape.branch.condition!=address()){
        walk_residency_dependency(names,shape.branch.yes,walk);
        walk_residency_dependency(names,shape.branch.no,walk);
    }else if(shape.origins!=address()){
        walk(names,DependencyList::Origins,shape.origins);
    }
}

void walk_dependency_model(address names,address value,usize residency_offset,usize elements_offset,
    cfn<u32,address> maximum,
    cfn<void,address,DependencyList,address> walk) on cpu
    requires nonzero(maximum) requires nonzero(walk) {
    let returned=unsafe_position<BoxedPayloadLayout>(value);
    address slot=unsafe_address(address_bits(value)+size_of<ResidencyHeader>());
    if(returned.tag==u32(ReturnedTag::Dataset)){
        walk_residency_dependency(names,unsafe_address(address_bits(returned.payload)+residency_offset),walk);
        if(maximum(slot)!=0){
            let element=element_known(returned.payload,elements_offset);
            if(element!=address()){
                walk_dependency_model(names,element,residency_offset,elements_offset,maximum,walk);
            }
        }
    }else if(returned.tag==u32(ReturnedTag::OwnedValue)){
        walk(names,DependencyList::Payloads,slot);
    }
}

extern "C" void collect_residency_dependencies(address names,address cursor,
    usize residency_offset,usize elements_offset,
    cfn<DependencyItem,address> next,
    cfn<void,address,address> insert,
    cfn<u32,address> maximum,
    cfn<void,address,DependencyList,address> walk) on cpu
    requires nonzero(next) requires nonzero(insert)
    requires nonzero(maximum) requires nonzero(walk) {
    DependencyItem item=next(cursor);
    while(item.kind!=DependencyItemKind::End){
        if(item.kind==DependencyItemKind::Reference){
            insert(names,item.value);
            walk(names,DependencyList::Arguments,item.arguments);
        }else if(item.kind==DependencyItemKind::Model){
            walk_dependency_model(names,item.value,residency_offset,elements_offset,maximum,walk);
        }else if(item.kind==DependencyItemKind::Residency){
            walk_residency_dependency(names,item.value,walk);
        }
        item=next(cursor);
    }
}

address residency_work_slot(address work,u64 index) on cpu {
    return unsafe_address(address_bits(work)+index*size_of<ResidencyContractWork>());
}

extern "C" void walk_residency_contracts(address context,ResidencyContractHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.begin) requires nonzero(host.next) {
    address work=address();
    u64 capacity=0u64;
    u64 count=0u64;
    ResidencyContractWork current=host.root(context);
    while(address_bits(current.name.bytes)!=0u64){
        host.begin(context,current);
        ResidencyContractStep next=host.next(context,current.provider);
        while(next.state==ResidencyContractState::Known || next.state==ResidencyContractState::Loaded){
            if(next.state==ResidencyContractState::Loaded){
                if(count==capacity){
                    u64 grown=max(4u64,capacity*2u64);
                    usize bytes=grown*size_of<ResidencyContractWork>();
                    work=realloc_bytes(work,bytes);
                    capacity=grown;
                }
                unsafe_position<ResidencyContractWork>(residency_work_slot(work,count))=next.work;
                count+=1u64;
            }
            next=host.next(context,current.provider);
        }
        if(next.state==ResidencyContractState::Failed){break;}
        if(count==0u64){
            current=host.root(context);
        }else{
            count-=1u64;
            current=unsafe_position<ResidencyContractWork>(residency_work_slot(work,count));
        }
    }
    free_bytes(work);
}

bool same_residency_condition(address a,address b) on cpu {
    return a!=address() && equal_condition_structure(condition_roots(a),condition_roots(b));
}

ChoiceAction choose_condition_action(address when, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    let roots = condition_roots(when);
    if (possible(roots.when_false) == 0 && possible(roots.when_true) == 0) { return ChoiceAction::Absent; }
    let no_source = clause_source(roots.when_false);
    let yes_source = clause_source(roots.when_true);
    if (no_source.kind == 0 && yes_source.kind != 0) { return ChoiceAction::Yes; }
    if (no_source.kind != 0 && yes_source.kind == 0) { return ChoiceAction::No; }
    if (no_source.kind == 1 && no_source.empty != 0 && yes_source.kind == 1 && yes_source.empty != 0) {
        return ChoiceAction::Join;
    }
    return ChoiceAction::Select;
}

bool earlier_exclusive(address candidate, address limit, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    return candidate != address()
        && compare_proof_condition(condition_roots(candidate), condition_roots(limit)) < 0
        && condition_exclusive(candidate, possible);
}

u32 choose_split_mask(address when, address left_cond, address right_cond, cfn<u32,address> possible) on cpu
    requires nonzero(possible) {
    bool left_ok = earlier_exclusive(left_cond, when, possible);
    bool right_ok = earlier_exclusive(right_cond, when, possible);
    if (!left_ok && !right_ok) { return 0; }
    if (left_ok && !right_ok) { return 1; }
    if (!left_ok && right_ok) { return 2; }
    i32 cmp = compare_proof_condition(condition_roots(left_cond), condition_roots(right_cond));
    if (cmp < 0) { return 1; }
    if (cmp > 0) { return 2; }
    return 3;
}

extern "C" ChoicePlan choose_residency(address when,address yes,address no,
    cfn<ResidencyBranch,address> selected,cfn<u32,address,address> equal,cfn<u32,address> possible) on cpu
    requires nonzero(selected) requires nonzero(equal) requires nonzero(possible) {
    let plan=ChoicePlan(choose_condition_action(when,possible),0u64,0u64,0,0);
    if(plan.action!=ChoiceAction::Select){return plan;}

    address left_value=yes;
    address right_value=no;
    ResidencyBranch left=selected(left_value);
    ResidencyBranch right=selected(right_value);
    // Projected conditions can overlap. Absorb a repeated condition only
    // when the matching arm already supplies the same source.
    while(true){
        if(same_residency_condition(right.condition,when) && equal(left_value,right.yes)!=0){
            right_value=right.no;
            plan.no_depth+=1u64;
            right=selected(right_value);
        }else if(same_residency_condition(left.condition,when) && equal(right_value,left.no)!=0){
            left_value=left.yes;
            plan.yes_depth+=1u64;
            left=selected(left_value);
        }else{
            break;
        }
    }
    bool exclusive=condition_exclusive(when,possible);
    if(exclusive){
        if(same_residency_condition(left.condition,when)){
            left_value=left.yes;
            plan.yes_depth+=1u64;
            left=selected(left_value);
        }
        if(same_residency_condition(right.condition,when)){
            right_value=right.no;
            plan.no_depth+=1u64;
            right=selected(right_value);
        }
    }
    if(equal(left_value,right_value)!=0){
        plan.action=ChoiceAction::Yes;
        return plan;
    }
    if(!exclusive){return plan;}

    // Only exclusive branches can move ahead of the current condition.
    u32 mask=choose_split_mask(when,left.condition,right.condition,possible);
    plan.split_yes=mask & 1;
    plan.split_no=(mask >> 1) & 1;
    return plan;
}

extern "C" JoinPlan join_residency(address left,address right,
    cfn<u32,address,address> equal,cfn<u32,address> possible,cfn<u32,address> empty) on cpu
    requires nonzero(equal) requires nonzero(possible) requires nonzero(empty) {
    let plan=JoinPlan(JoinAction::Keep,0,address(),right,right);
    if(equal(left,right)!=0){return plan;}
    ResidencyNode a=residency_node(left);
    ResidencyNode b=residency_node(right);
    bool left_selected=a.branch.condition!=address();
    bool right_selected=b.branch.condition!=address();
    bool left_origins=a.origins!=address();
    bool right_origins=b.origins!=address();
    if(!right_selected && !right_origins){return plan;}
    if(!left_selected && !left_origins){plan.action=JoinAction::Copy;return plan;}
    if(left_origins && right_origins){
        plan.action=empty(a.origins)!=0 || empty(b.origins)!=0 ? JoinAction::Clear : JoinAction::Extend;
        return plan;
    }

    plan.action=JoinAction::Select;
    if(left_selected && (!right_selected || compare_proof_condition(condition_roots(a.branch.condition),condition_roots(b.branch.condition))<=0)){
        plan.split_left=1;
        plan.condition=a.branch.condition;
        // An overlapping right selection remains a whole value in both arms.
        if(same_residency_condition(b.branch.condition,plan.condition) && condition_exclusive(plan.condition,possible)){
            plan.right_yes=b.branch.yes;
            plan.right_no=b.branch.no;
        }
    }else{
        plan.condition=b.branch.condition;
        plan.right_yes=b.branch.yes;
        plan.right_no=b.branch.no;
    }
    return plan;
}

extern "C" void collect_query_value_key(address context,QueryValuePath visit,
    cfn<void,address,address,address> collect) on cpu
    requires nonzero(collect) {
    address stack = alloc_bytes(4u64 * size_of<ResidencyWalkFrame>());
    u64 cap = 4u64;
    u64 len = 1u64;
    unsafe_position<ResidencyWalkFrame>(stack) = ResidencyWalkFrame(visit.value, unsafe_position<address>(visit.path), 0);
    while (len != 0u64) {
        len -= 1u64;
        ResidencyWalkFrame cur = unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>()));
        ResidencyNode shape = residency_node(cur.value);
        if (shape.branch.condition != address()) {
            if (len + 2u64 > cap) {
                cap = cap * 2u64;
                stack = realloc_bytes(stack, cap * size_of<ResidencyWalkFrame>());
            }
            address no_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(shape.branch.condition, 0)));
            address yes_path = combine_clause_both(cur.path, unsafe_position<address>(condition_case_slot(shape.branch.condition, 1)));
            unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + len * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(shape.branch.no, no_path, 1);
            unsafe_position<ResidencyWalkFrame>(unsafe_address(address_bits(stack) + (len + 1u64) * size_of<ResidencyWalkFrame>())) = ResidencyWalkFrame(shape.branch.yes, yes_path, 1);
            len += 2u64;
        } else if (shape.origins != address()) {
            collect(context, shape.origins, address_of(cur.path));
        }
        if (cur.owned != 0) { clause_release(cur.path); }
    }
    free_bytes(stack);
}

extern "C" void collect_query_origin_keys(address context,address cursor,address wanted,
    cfn<address,address> next,cfn<u32,address,address> matches,
    cfn<void,address,KeyOriginProjection,address> append) on cpu
    requires nonzero(next) requires nonzero(matches) requires nonzero(append) {
    address origin=next(cursor);
    while(origin!=address()){
        let tag=unsafe_position<ResidencyOriginTag>(origin);
        if(tag==ResidencyOriginTag::Input){
            address input=origin_payload(origin);
            bool retain=wanted!=address() && matches(wanted,input)!=0;
            append(context,KeyOriginProjection::Input,retain ? input : address());
        }else if(tag==ResidencyOriginTag::Output){
            append(context,KeyOriginProjection::Output,origin_payload(origin));
        }else{
            append(context,KeyOriginProjection::Concrete,origin);
        }
        origin=next(cursor);
    }
}

extern "C" void walk_resource_paths(address context,address value,u32 is_owned,usize elements_offset,
    EmptyElements empty,ResourcePathHost host) on cpu
    requires nonzero(host.dataset) requires nonzero(host.maximum)
    requires nonzero(host.owned) requires nonzero(host.field) requires nonzero(host.edge) {
    address owned_value=address();
    if(is_owned!=0){
        owned_value=value;
    }else{
        let returned=unsafe_position<BoxedPayloadLayout>(value);
        address slot=unsafe_address(address_bits(value)+size_of<ResidencyHeader>());
        if(returned.tag==u32(ReturnedTag::Dataset)){
            host.dataset(context,slot);
            if(host.maximum(slot)==0){
                if(empty==EmptyElements::Record){host.edge(context,PathPart::Elements,0u64,address());}
            }else{
                address child=element_known(returned.payload,elements_offset);
                if(child!=address()){host.edge(context,PathPart::Elements,0u64,child);}
            }
            return;
        }
        if(returned.tag!=u32(ReturnedTag::OwnedValue)){return;}
        owned_value=slot;
    }
    AvailabilityNode node=host.owned(owned_value);
    u64 field=0u64;
    while(field<node.fields){
        address child=host.field(owned_value,field);
        if(child!=address()){host.edge(context,PathPart::Field,field,child);}
        field+=1u64;
    }
}

struct ResourceOutputSegment { address parent; address fields; usize count; };
struct ResourceOutputWalk { address context; ResourceOutputHost host; u32 borrow; };
struct ReturnPaths { address words; usize count; usize capacity; };

address return_path_word(address words, usize index) on cpu {
    return unsafe_address(address_bits(words) + index * size_of<usize>());
}

struct OwnedResourceOutputPath { u64 strong; usize depth; };

address resource_path_offsets(address path) on cpu {
    return unsafe_address(address_bits(path)+size_of<OwnedResourceOutputPath>());
}

extern "C" address own_resource_output_path(address tail,usize depth) on cpu {
    if(depth==0u64){return address();}
    let limit=9223372036854775807u64/size_of<usize>();
    let header=size_of<OwnedResourceOutputPath>()/size_of<usize>();
    if(depth>=limit-header){abort_memory();}
    let prefix=header+depth+1u64;
    address cursor=tail;
    usize words=0u64;
    while(cursor!=address()){
        let part=unsafe_position<ResourceOutputSegment>(cursor);
        if(part.count>limit-prefix-words){abort_memory();}
        words+=part.count;
        cursor=part.parent;
    }
    let path=alloc_bytes((prefix+words)*size_of<usize>());
    unsafe_position<OwnedResourceOutputPath>(path)=OwnedResourceOutputPath(1u64,depth);
    let offsets=resource_path_offsets(path);
    let records=return_path_word(path,prefix);
    unsafe_position<usize>(return_path_word(offsets,depth))=words;
    cursor=tail;
    usize index=depth;
    while(cursor!=address()){
        let part=unsafe_position<ResourceOutputSegment>(cursor);
        words-=part.count;
        index-=1u64;
        unsafe_position<usize>(return_path_word(offsets,index))=words;
        if(part.count!=0u64){copy_bytes(return_path_word(records,words),part.fields,part.count*size_of<usize>());}
        cursor=part.parent;
    }
    return path;
}

extern "C" void retain_resource_output_path(address path) on cpu {
    if(path==address()){return;}
    let previous=atomic_add(unsafe_position<atomic<u64>>(path),1u64,relaxed);
    if(previous>9223372036854775807u64){abort_memory();}
}

extern "C" void release_resource_output_path(address path) on cpu {
    if(path!=address()&&atomic_sub(unsafe_position<atomic<u64>>(path),1u64,acq_rel)==1u64){
        free_bytes(path);
    }
}

extern "C" usize resource_output_depth(address path) on cpu {
    return path==address() ? 0u64 : unsafe_position<OwnedResourceOutputPath>(path).depth;
}

extern "C" BorrowResourceFields resource_output_fields(address path,usize index) on cpu {
    let depth=resource_output_depth(path);
    if(index>=depth){return BorrowResourceFields(address(),0u64);}
    let offsets=resource_path_offsets(path);
    let start=unsafe_position<usize>(return_path_word(offsets,index));
    let end=unsafe_position<usize>(return_path_word(offsets,index+1u64));
    return BorrowResourceFields(return_path_word(offsets,depth+1u64+start),end-start);
}

i32 order_resource_number(usize a,usize b) on cpu {
    return a==b ? i32(0) : a<b ? i32(-1) : i32(1);
}

i32 order_resource_fields(BorrowResourceFields a,BorrowResourceFields b) on cpu {
    let shared=min(a.count,b.count);
    usize index=0u64;
    while(index<shared){
        let order=order_resource_number(unsafe_position<usize>(return_path_word(a.fields,index)),
            unsafe_position<usize>(return_path_word(b.fields,index)));
        if(order!=0){return order;}
        index+=1u64;
    }
    return order_resource_number(a.count,b.count);
}

extern "C" i32 compare_resource_output_key(address left,address right) on cpu {
    let a=unsafe_position<BorrowResourceKey>(left);
    let b=unsafe_position<BorrowResourceKey>(right);
    let root=order_resource_number(a.root,b.root);
    if(root!=0 || a.path==b.path){return root;}
    let count_a=resource_output_depth(a.path);
    let count_b=resource_output_depth(b.path);
    let shared=min(count_a,count_b);
    usize index=0u64;
    while(index<shared){
        let order=order_resource_fields(resource_output_fields(a.path,index),resource_output_fields(b.path,index));
        if(order!=0){return order;}
        index+=1u64;
    }
    return order_resource_number(count_a,count_b);
}

address borrow_model_resource(address model) on cpu {
    return return_path_word(model,1u64);
}

extern "C" i32 compare_borrow_model_output(address left,address right) on cpu {
    let a=unsafe_position<BorrowModelOutputKind>(left);
    let b=unsafe_position<BorrowModelOutputKind>(right);
    if(a!=b){return order_resource_number(u64(u32(a)),u64(u32(b)));}
    if(a==BorrowModelOutputKind::Value){
        return order_resource_number(unsafe_position<BorrowModelValueKey>(left).component,
            unsafe_position<BorrowModelValueKey>(right).component);
    }
    let order=compare_resource_output_key(borrow_model_resource(left),borrow_model_resource(right));
    if(order!=0 || a!=BorrowModelOutputKind::Element){return order;}
    return order_resource_number(unsafe_position<BorrowModelElementKey>(left).component,
        unsafe_position<BorrowModelElementKey>(right).component);
}

address borrow_output_model(address output,BorrowOutputKind kind) on cpu {
    return return_path_word(output,kind==BorrowOutputKind::Returned ? 1u64 : 2u64);
}

extern "C" i32 compare_borrow_output(address left,address right) on cpu {
    let a=unsafe_position<BorrowOutputKind>(left);
    let b=unsafe_position<BorrowOutputKind>(right);
    if(a!=b){return order_resource_number(u64(u32(a)),u64(u32(b)));}
    if(a==BorrowOutputKind::Written){
        let order=order_resource_number(unsafe_position<usize>(return_path_word(left,1u64)),
            unsafe_position<usize>(return_path_word(right,1u64)));
        if(order!=0){return order;}
    }
    return compare_borrow_model_output(borrow_output_model(left,a),borrow_output_model(right,b));
}

extern "C" i32 compare_borrow_call_result(address left,address right) on cpu {
    let order=order_resource_number(unsafe_position<usize>(left),unsafe_position<usize>(right));
    return order==0 ? compare_borrow_output(return_path_word(left,1u64),return_path_word(right,1u64)) : order;
}

address borrow_call_resource_path(address owner) on cpu {
    let output=return_path_word(owner,1u64);
    let model=borrow_output_model(output,unsafe_position<BorrowOutputKind>(output));
    return unsafe_position<BorrowModelOutputKind>(model)==BorrowModelOutputKind::Value
        ? address() : unsafe_position<BorrowResourceKey>(borrow_model_resource(model)).path;
}

extern "C" void clone_borrow_call_result(address source,address output) on cpu {
    retain_resource_output_path(borrow_call_resource_path(source));
    move_borrow_call_result(source,output);
}

extern "C" void move_borrow_call_result(address source,address output) on cpu {
    copy_bytes(output,source,size_of<BorrowCallOutputStorage>());
}

extern "C" void release_borrow_call_result(address owner) on cpu {
    release_resource_output_path(borrow_call_resource_path(owner));
}

extern "C" void collect_return_path(address context, address fields, usize count) on cpu {
    ReturnPaths paths = unsafe_position<ReturnPaths>(context);
    usize end = paths.count + count + 1u64;
    if (end > paths.capacity) {
        paths.capacity = max(end, max(paths.capacity * 2u64, 4u64));
        usize bytes = paths.capacity * size_of<usize>();
        paths.words = realloc_bytes(paths.words, bytes);
    }
    unsafe_position<usize>(return_path_word(paths.words, paths.count)) = count;
    usize index = 0u64;
    while (index < count) {
        unsafe_position<usize>(return_path_word(paths.words, paths.count + 1u64 + index)) =
            unsafe_position<usize>(return_path_word(fields, index));
        index += 1u64;
    }
    paths.count = end;
    unsafe_position<ReturnPaths>(context) = paths;
}

ReturnPaths return_paths(address ty, TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) {
    ReturnPaths paths = ReturnPaths(address(), 0u64, 0u64);
    dataset_paths(ty, host, address_of(paths), c_function(collect_return_path));
    return paths;
}

void walk_return_children(ResourceOutputWalk walk, address root, usize ordinal, address parent,
        address path, usize depth, bool parent_available) on cpu
    requires nonzero(walk.host.types.inspect) requires nonzero(walk.host.types.child)
    requires nonzero(walk.host.select) requires nonzero(walk.host.element)
    requires nonzero(walk.host.nonempty) requires nonzero(walk.host.emit) {
    ResourceOutputElement element = walk.host.element(parent);
    if (element.model == address()) { return; }

    ReturnPaths paths = return_paths(element.ty, walk.host.types);
    bool available = parent_available;
    bool check_parent = available && walk.borrow != 0;
    usize cursor = 0u64;
    while (cursor < paths.count) {
        usize count = unsafe_position<usize>(return_path_word(paths.words, cursor));
        address fields = return_path_word(paths.words, cursor + 1u64);
        cursor += count + 1u64;
        address child = walk.host.select(element.model, fields, count);
        if (child != address()) {
            if (check_parent) {
                available = walk.host.nonempty(parent) != 0;
                check_parent = false;
            }
            ResourceOutputSegment part = ResourceOutputSegment(path, fields, count);
            address data = available ? child : address();
            walk.host.emit(walk.context, ordinal, address_of(part), depth + 1u64, root, data);
            walk_return_children(walk, root, ordinal, child, address_of(part), depth + 1u64, available);
        }
    }
    free_bytes(paths.words);
}

extern "C" void visit_return_resources(ResourceOutputSource source, u32 borrow, address context,
        ResourceOutputHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.select) requires nonzero(host.element)
    requires nonzero(host.nonempty) requires nonzero(host.emit) {
    ResourceOutputWalk walk = ResourceOutputWalk(context, host, borrow);
    if (source.ty == address()) {
        host.emit(context, 0u64, address(), 0u64, source.model, source.model);
        walk_return_children(walk, source.model, 0u64, source.model, address(), 0u64, true);
        return;
    }

    ReturnPaths paths = return_paths(source.ty, host.types);
    usize cursor = 0u64;
    usize roots = 0u64;
    // Emit every root before its descendants. Reuse each consumed path row's space for its slot.
    while (cursor < paths.count) {
        usize count = unsafe_position<usize>(return_path_word(paths.words, cursor));
        address fields = return_path_word(paths.words, cursor + 1u64);
        cursor += count + 1u64;
        address data = host.select(source.model, fields, count);
        unsafe_position<address>(return_path_word(paths.words, roots)) = data;
        host.emit(context, roots, address(), 0u64, data, data);
        roots += 1u64;
    }
    usize ordinal = 0u64;
    while (ordinal < roots) {
        address data = unsafe_position<address>(return_path_word(paths.words, ordinal));
        if (data != address()) {
            walk_return_children(walk, data, ordinal, data, address(), 0u64, true);
        }
        ordinal += 1u64;
    }
    free_bytes(paths.words);
}

extern "C" ResidencyPrefix find_residency_prefix(address context,u64 fields,cfn<address,address,u64> lookup) on cpu
    requires nonzero(lookup) {
    u64 count=fields;
    address residency=lookup(context,count);
    while(residency==address() && count!=0u64){
        count-=1u64;
        residency=lookup(context,count);
    }
    return ResidencyPrefix(residency,count);
}

extern "C" u32 resolve_output_availability(address source,address value,usize elements_offset,
    OutputAvailabilityHost host) on cpu
    requires nonzero(host.owned) requires nonzero(host.present)
    requires nonzero(host.maximum) requires nonzero(host.field) requires nonzero(host.discard) {
    let returned=unsafe_position<BoxedPayloadLayout>(value);
    address slot=unsafe_address(address_bits(value)+size_of<ResidencyHeader>());
    if(returned.tag==u32(ReturnedTag::Dataset)){
        if(host.present(source,slot)==0){return 0;}
        if(host.maximum(slot)!=0){
            address element=element_known(returned.payload,elements_offset);
            if(element!=address()){resolve_output_availability(source,element,elements_offset,host);}
        }
        return 1;
    }
    if(returned.tag!=u32(ReturnedTag::OwnedValue)){return 1;}

    address owned_value=slot;
    AvailabilityNode node=host.owned(owned_value);
    u32 available=1;
    u64 index=0u64;
    while(index<node.fields){
        address field=host.field(owned_value,index);
        if(field!=address() && resolve_output_availability(source,field,elements_offset,host)==0){
            if(node.kind==AvailabilityKind::Variant){host.discard(owned_value,index);}
            else{available=0;}
        }
        index+=1u64;
    }
    return available;
}

extern "C" u32 bind_residency(ResidencyBinding visit,address value,
    cfn<u32,ResidencyBinding,ResidencyBranch> choice,
    cfn<u32,ResidencyBinding,address> origins) on cpu
    requires nonzero(choice) requires nonzero(origins) {
    ResidencyNode node=residency_node(value);
    if(node.branch.condition!=address()){return choice(visit,node.branch);}
    if(node.origins!=address()){return origins(visit,node.origins);}
    return 0;
}

extern "C" u32 bind_residency_origins(ResidencyBinding visit,address iterator,u64 count,
    cfn<address,address> next,cfn<void,address> unknown,
    cfn<u32,ResidencyBinding,address> input,
    cfn<void,ResidencyBinding,address> output,
    cfn<void,address,address> concrete) on cpu
    requires nonzero(next) requires nonzero(unknown)
    requires nonzero(input) requires nonzero(output) requires nonzero(concrete) {
    if(count==0u64){
        if(visit.materialize!=0){unknown(visit.result);}
        return 1;
    }
    address origin=next(iterator);
    if(visit.materialize==0 && count==1u64){
        if(origin!=address() && unsafe_position<ResidencyOriginTag>(origin)==ResidencyOriginTag::Input){
            return input(visit,origin_payload(origin));
        }
        return 1;
    }
    while(origin!=address()){
        let tag=unsafe_position<ResidencyOriginTag>(origin);
        if(tag==ResidencyOriginTag::Input){input(visit,origin_payload(origin));}
        else if(tag==ResidencyOriginTag::Output){output(visit,origin_payload(origin));}
        else{concrete(visit.result,origin);}
        origin=next(iterator);
    }
    return u32(unsafe_position<u32>(visit.result)!=0);
}

extern "C" void check_loop_residency(address context, address uses, usize count, usize stride, usize payload_offset,
    cfn<void,address> begin,
    cfn<u32,address,address> collect,
    cfn<u32,address,address> compare) on cpu
    requires nonzero(begin) requires nonzero(collect) requires nonzero(compare) {
    usize first = count;
    usize index = 0u64;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1) {
            first = index;
            break;
        }
        index += 1u64;
    }
    if (first == count) { return; }

    begin(context);
    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1
            && collect(context, unsafe_address(address_bits(item) + payload_offset)) == 0) {
            return;
        }
        index += 1u64;
    }

    index = first;
    while (index < count) {
        address item = unsafe_address(address_bits(uses) + index * stride);
        if (unsafe_position<u32>(item) == 1
            && compare(context, unsafe_address(address_bits(item) + payload_offset)) == 0) {
            return;
        }
        index += 1u64;
    }
}

extern "C" void refine_loop_residency(address required,address value,
    cfn<void,address,address,ResidencyBranch> branch,
    cfn<void,address,address,address> origins) on cpu
    requires nonzero(branch) requires nonzero(origins) {
    ResidencyNode node=residency_node(value);
    if(node.branch.condition!=address()){branch(required,value,node.branch);}
    else if(node.origins!=address()){origins(required,value,node.origins);}
}

extern "C" void refine_loop_origins(address context,address result,
    cfn<LoopRefineOrigin,address> next,
    cfn<void,address> empty,
    cfn<void,address,address> apply,
    cfn<void,address> merge) on cpu
    requires nonzero(next) requires nonzero(empty) requires nonzero(apply) requires nonzero(merge) {
    LoopRefineOrigin origin=next(context);
    if(origin.present==0){empty(result);return;}
    while(origin.present!=0){
        if(origin.requirements!=address()){apply(context,origin.requirements);}
        merge(context);
        origin=next(context);
    }
}

extern "C" RequirementAdmission admit_residency_requirement(address path, ResidencyTarget target, address cursor,
    cfn<u32,address> possible,
    cfn<RequirementGroup,address> next_group,
    cfn<address,address> next_condition,
    cfn<u32,address> overlaps) on cpu
    requires nonzero(possible) requires nonzero(next_group)
    requires nonzero(next_condition) requires nonzero(overlaps) {
    if (possible(path) == 0) { return RequirementAdmission::Inactive; }
    RequirementGroup group = next_group(cursor);
    while (group.present != 0) {
        if (group.target != target) {
            address condition = next_condition(cursor);
            while (condition != address()) {
                let assumed = assume_condition_clause(condition, path, 1);
                let conflict = overlaps(address_of(assumed)) != 0;
                clause_release(assumed);
                if (conflict) { return RequirementAdmission::Conflict; }
                condition = next_condition(cursor);
            }
        }
        group = next_group(cursor);
    }
    return RequirementAdmission::Accept;
}

extern "C" u32 check_residency_query_guards(address context,address cursor,ResidencyGuard first,
    cfn<ResidencyGuard,address> next,cfn<u32,address,ResidencyGuard> check) on cpu
    requires nonzero(next) requires nonzero(check) {
    ResidencyGuard guard=first;
    while(true){
        if(check(context,guard)==0){return 0;}
        guard=next(cursor);
        if(guard.condition==address()){return 1;}
    }
}

extern "C" void refine_loop_guards(address value,address cursor,
    cfn<ResidencyGuard,address> next,cfn<void,address,ResidencyGuard> select) on cpu
    requires nonzero(next) requires nonzero(select) {
    ResidencyGuard guard=next(cursor);
    while(guard.condition!=address()){
        select(value,guard);
        guard=next(cursor);
    }
}
