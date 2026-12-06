module bootstrap.ownership_path;
import bootstrap.type_layout;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address rows, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address rows) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

address input_path_part(ResidencyInputPath path, usize index) on cpu {
    return unsafe_address(address_bits(path.parts) + index * path.stride);
}

extern "C" usize residency_input_depth(ResidencyInputPath path) on cpu requires nonzero(path.kind) {
    usize count = 0u64;
    usize index = 0u64;
    while (index < path.count) {
        if (path.kind(input_path_part(path, index)) != ResidencyInputPart::Field) { count += 1u64; }
        index += 1u64;
    }
    return count;
}

extern "C" usize project_residency_input(ResidencyInputPath path, ResidencyInputMode mode, usize base,
    address output, cfn<void,address,usize,address,ResidencyInputWrite,usize> emit) on cpu
    requires nonzero(path.kind) requires nonzero(emit) {
    usize index = path.count;
    usize ordinal = base;
    // Number logical elements from the leaf; fields never consume an ordinal.
    while (index != 0u64) {
        index -= 1u64;
        address part = input_path_part(path, index);
        ResidencyInputPart kind = path.kind(part);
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
    cfn<void,address,address,usize> emit) on cpu requires nonzero(path.kind) requires nonzero(emit) {
    usize index = path.count;
    usize ordinal = 0u64;
    while (index != 0u64) {
        index -= 1u64;
        address part = input_path_part(path, index);
        if (path.kind(part) != ResidencyInputPart::Field) {
            emit(output, part, ordinal);
            ordinal += 1u64;
        }
    }
}

extern "C" Cursor start() on cpu {return Cursor(0,0u64);}
extern "C" u32 ownership(u32 kind,u32 truth) on cpu {
 if(kind==3&&truth!=2){return truth!=0 ? 1 : 0;}return kind;
}
extern "C" u32 possible(u32 truth) on cpu {return truth!=0 ? 1 : 0;}
extern "C" ResidencyStep residency_step(Cursor state,ResidencyFacts f) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return ResidencyStep(c,ResidencyNeed::Inspect);}
 if(c.phase==1){
  if(f.selected!=0){c.phase=2;return ResidencyStep(c,ResidencyNeed::Query);}
  c.phase=8;return ResidencyStep(c,ResidencyNeed::Copy);
 }
 if(c.phase==2){
  if(f.truth==1){c.phase=8;return ResidencyStep(c,ResidencyNeed::Yes);}
  if(f.truth==0){c.phase=8;return ResidencyStep(c,ResidencyNeed::No);}
  c.phase=3;return ResidencyStep(c,ResidencyNeed::Left);
 }
 if(c.phase==3){c.phase=4;return ResidencyStep(c,ResidencyNeed::Right);}
 if(c.phase==4){c.phase=8;return ResidencyStep(c,ResidencyNeed::Conditional);}
 return ResidencyStep(c,ResidencyNeed::Complete);
}
extern "C" ModelStep model_step(Cursor state,ModelFacts f) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return ModelStep(c,ModelNeed::Inspect);}
 if(c.phase==1){
  if(f.kind==2){c.phase=2;return ModelStep(c,ModelNeed::Ownership);}
  if(f.kind==3){c.phase=10;return ModelStep(c,ModelNeed::Ownership);}
  return ModelStep(c,ModelNeed::Complete);
 }
 if(c.phase==2){c.phase=3;return ModelStep(c,ModelNeed::Residency);}
 if(c.phase==3){
  c.phase=8;return ModelStep(c,f.initialization!=0 ? ModelNeed::Initialization : ModelNeed::Complete);
 }
 if(c.phase==10){c.phase=11;c.index=0u64;}
 if(c.phase==12&&f.present!=0){c.phase=13;return ModelStep(c,ModelNeed::Recurse);}
 if(c.phase==12||c.phase==13){c.index+=1u64;c.phase=11;}
 if(c.phase==11&&c.index<f.count){c.phase=12;return ModelStep(c,ModelNeed::Child);}
 return ModelStep(c,ModelNeed::Complete);
}
extern "C" MetadataStep metadata_step(Cursor state,MetadataFacts f) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return MetadataStep(c,MetadataNeed::Inspect);}
 if(c.phase==1){
  if(f.kind==2||(f.kind==3&&f.presence!=0)){
   if(f.forget==0){c.phase=2;return MetadataStep(c,f.resolved!=0 ? MetadataNeed::ResolvedAvailability : MetadataNeed::Availability);}
   c.phase=3;
  }else if(f.kind==3){
   c.phase=10;c.index=0u64;
  }else{return MetadataStep(c,MetadataNeed::Complete);}
 }
 if(c.phase==2){
  if(f.available==0){return MetadataStep(c,MetadataNeed::Complete);}
  c.phase=3;
 }
 if(c.phase==3){
  if(f.place!=0){c.phase=8;return MetadataStep(c,f.forget!=0 ? MetadataNeed::Forget : MetadataNeed::Initialize);}
  return MetadataStep(c,MetadataNeed::Complete);
 }
 if(c.phase==11&&f.owns!=0){
  if(f.place!=0){c.phase=12;return MetadataStep(c,MetadataNeed::Project);}
  c.phase=13;return MetadataStep(c,MetadataNeed::Recurse);
 }
 if(c.phase==12){c.phase=13;return MetadataStep(c,MetadataNeed::Recurse);}
 if(c.phase==11||c.phase==13){c.index+=1u64;c.phase=10;}
 if(c.phase==10&&c.index<f.count){c.phase=11;return MetadataStep(c,MetadataNeed::Child);}
 return MetadataStep(c,MetadataNeed::Complete);
}
extern "C" IntersectStep intersect_step(Cursor state,IntersectFacts f) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return IntersectStep(c,IntersectNeed::Contains);}
 if(c.phase==1){
  if(f.hit!=0){return IntersectStep(c,IntersectNeed::Yes);}
  if(f.indexed==0){return IntersectStep(c,IntersectNeed::No);}
  c.index=0u64;
 }
 if(c.phase==3){
  if(f.child!=0){return IntersectStep(c,IntersectNeed::Yes);}
  c.index+=1u64;
 }
 if(c.index>=f.count){return IntersectStep(c,IntersectNeed::No);}
 c.phase=3;return IntersectStep(c,IntersectNeed::Child);
}

extern "C" u32 compare_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.equivalent)
    requires nonzero(host.selected)
    requires nonzero(host.project)
    requires nonzero(host.leaf) {
    if(host.possible(pair.path)==0 || address_bits(pair.left)==address_bits(pair.right)){return 1;}
    if(address_bits(host.selected(pair.left).condition)!=0u64 ||
       address_bits(host.selected(pair.right).condition)!=0u64){
        return host.project(context,pair);
    }
    if(host.equivalent(pair.left,pair.right)!=0){return 1;}
    return host.leaf(context,pair);
}

extern "C" u32 compare_projected_residency(address context,ResidencyPair pair,ResidencyCompareHost host) on cpu
    requires nonzero(host.equivalent)
    requires nonzero(host.selected)
    requires nonzero(host.branch)
    requires nonzero(host.leaf) {
    if(host.equivalent(pair.left,pair.right)!=0){return 1;}
    ResidencyBranch left=host.selected(pair.left);
    if(address_bits(left.condition)!=0u64){
        if(host.branch(context,ResidencyPair(left.yes,pair.right,pair.path),left.condition,1)==0){return 0;}
        return host.branch(context,ResidencyPair(left.no,pair.right,pair.path),left.condition,0);
    }
    ResidencyBranch right=host.selected(pair.right);
    if(address_bits(right.condition)!=0u64){
        if(host.branch(context,ResidencyPair(pair.left,right.yes,pair.path),right.condition,1)==0){return 0;}
        return host.branch(context,ResidencyPair(pair.left,right.no,pair.path),right.condition,0);
    }
    return host.leaf(context,pair);
}

extern "C" ResidencyVisitResult check_residency(address context,ResidencyVisit visit,ResidencyCheckHost host) on cpu
    requires nonzero(host.possible) requires nonzero(host.inspect)
    requires nonzero(host.branch) requires nonzero(host.origins) {
    if(visit.mode!=ResidencyCheckMode::Query && host.possible(visit.path)==0){
        return ResidencyVisitResult(1,visit.deferred);
    }
    let shape=host.inspect(visit.value);
    if(address_bits(shape.branch.condition)!=0u64){
        ResidencyVisit branch=visit;
        branch.value=shape.branch.yes;
        let yes=host.branch(context,branch,shape.branch.condition,1);
        if(yes.accepted==0){return yes;}
        branch.value=shape.branch.no;
        branch.deferred=yes.deferred;
        return host.branch(context,branch,shape.branch.condition,0);
    }
    if(address_bits(shape.origins)==0u64){return ResidencyVisitResult(1,visit.deferred);}
    return host.origins(context,visit,shape.origins);
}

extern "C" ResidencyVisitResult check_residency_origins(address context,ResidencyVisit visit,address iterator,ResidencyOriginsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.overlaps)
    requires nonzero(host.same_input) requires nonzero(host.insert) {
    u32 deferred=visit.deferred;
    bool query=visit.mode==ResidencyCheckMode::Query;
    ResidencyOriginItem origin=host.next(iterator);
    if(origin.kind==ResidencyOriginKind::End){
        return ResidencyVisitResult(u32(query && host.overlaps(visit.path)==0),deferred);
    }
    while(origin.kind!=ResidencyOriginKind::End){
        u32 accepted=1;
        if(origin.kind==ResidencyOriginKind::Cpu || origin.kind==ResidencyOriginKind::Gpu){
            u32 target=origin.kind==ResidencyOriginKind::Cpu ? 0 : 1;
            accepted=u32(visit.target==target || (query && host.overlaps(visit.path)==0));
        }else if(origin.kind==ResidencyOriginKind::Output){
            accepted=u32(visit.mode==ResidencyCheckMode::Known || (query && host.overlaps(visit.path)==0));
        }else if(visit.mode==ResidencyCheckMode::Require){
            accepted=host.insert(context,origin.value,visit.target,visit.path);
        }else if(query){
            bool wanted=address_bits(visit.wanted)!=0u64;
            bool matches=wanted && host.same_input(visit.wanted,origin.value)!=0;
            if((deferred==0 || matches) && (wanted || host.overlaps(visit.path)!=0)){
                deferred=1;
                if(matches){accepted=host.insert(context,origin.value,visit.target,visit.path);}
            }
        }
        if(accepted==0){return ResidencyVisitResult(0,deferred);}
        origin=host.next(iterator);
    }
    return ResidencyVisitResult(1,deferred);
}

extern "C" void bind_argument(address context,u64 prefix,ArgumentBindingHost host) on cpu
    requires nonzero(host.bind_root)
    requires nonzero(host.next_descendant)
    requires nonzero(host.declared_at)
    requires nonzero(host.bind_child) {
    host.bind_root(context);
    ArgumentDescendant next=host.next_descendant(context);
    while(next.fields!=0u64){
        if(next.bound==0){
            u64 fields=next.fields;
            while(fields>prefix && host.declared_at(context,fields)==0){
                fields-=1u64;
            }
            if(fields==prefix){host.bind_child(context);}
        }
        next=host.next_descendant(context);
    }
}

extern "C" void traverse_residency_query(address context,ResidencyQueryHost host) on cpu
    requires nonzero(host.consume) requires nonzero(host.next_child)
    requires nonzero(host.leave) requires nonzero(host.project) {
    if(host.consume(context)==0){return;}
    while(true){
        let child=host.next_child(context);
        if(address_bits(child)==0u64){
            if(host.leave(context)==0){return;}
        }else if(host.project(context,child)!=0 && host.consume(context)==0){
            return;
        }
    }
}

extern "C" u32 enter_residency_query_child(address context,address child,address path,ResidencyQueryChildHost host) on cpu
    requires nonzero(host.possible) requires nonzero(host.enter) requires nonzero(host.release) {
    if(host.possible(path)==0){
        host.release(path);
        return 0;
    }
    return host.enter(context,child,path);
}

extern "C" address infer_residency_uses(address context,ResidencyInferenceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.evaluate)
    requires nonzero(host.require_at) requires nonzero(host.require_same) {
    ResidencyUseRow row=host.next(context);
    while(row.kind!=ResidencyUseKind::End){
        if(host.evaluate(context,row.first,row.path,0)!=0){
            if(row.kind==ResidencyUseKind::At){
                if(host.require_at(context,row.path,row.target)==0){return row.original;}
            }else if(host.evaluate(context,row.second,row.path,1)!=0
                     && host.require_same(context,row.path)==0){
                return row.original;
            }
        }
        row=host.next(context);
    }
    return address();
}

extern "C" u32 resolve_residency_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.possible)
    requires nonzero(host.selected)
    requires nonzero(host.truth)
    requires nonzero(host.under)
    requires nonzero(host.both)
    requires nonzero(host.origins) {
    if(host.possible(visit.path)==0){return 0;}
    return resolve_viable_source(context,visit,host);
}

extern "C" u32 resolve_viable_source(address context,SourceVisit visit,ResidencySourceHost host) on cpu
    requires nonzero(host.selected)
    requires nonzero(host.truth)
    requires nonzero(host.under)
    requires nonzero(host.both)
    requires nonzero(host.origins) {
    ResidencyBranch branch=host.selected(visit.value);
    if(address_bits(branch.condition)==0u64){
        return host.origins(context,visit);
    }
    if(address_bits(visit.result)!=0u64){
        u32 truth=host.truth(branch.condition,visit.path);
        if(truth!=2){
            address child=truth==1 ? branch.yes : branch.no;
            return resolve_viable_source(context,SourceVisit(child,visit.path,visit.result),host);
        }
        host.both(context,visit,branch);
        return 0;
    }
    SourceVisit positive=SourceVisit(branch.yes,visit.path,visit.result);
    if(host.under(context,positive,branch.condition,1)!=0){return 1;}
    return host.under(context,SourceVisit(branch.no,visit.path,visit.result),branch.condition,0);
}

extern "C" u32 resolve_resource_origins(address cursor,u32 collect,ResourceOriginHost host) on cpu
    requires nonzero(host.next)
    requires nonzero(host.append)
    requires nonzero(host.output) {
    ResourceOrigin origin=host.next(cursor);
    while(origin.kind!=ResourceOriginKind::End){
        if(origin.kind==ResourceOriginKind::Concrete){
            if(collect==0){return 1;}
            host.append(cursor,origin.value);
        }else if(host.output(cursor,origin.value)!=0 && collect==0){return 1;}
        origin=host.next(cursor);
    }
    return 0;
}

void walk_residency_dependency(address names,address value,DependencyHost host) on cpu
    requires nonzero(host.residency) requires nonzero(host.walk) {
    ResidencyCheckNode shape=host.residency(value);
    if(address_bits(shape.branch.condition)!=0u64){
        walk_residency_dependency(names,shape.branch.yes,host);
        walk_residency_dependency(names,shape.branch.no,host);
    }else if(address_bits(shape.origins)!=0u64){
        host.walk(names,DependencyList::Origins,shape.origins);
    }
}

void walk_dependency_model(address names,address value,DependencyHost host) on cpu
    requires nonzero(host.model) requires nonzero(host.residency) requires nonzero(host.walk) {
    ReturnedResidency model=host.model(value);
    if(address_bits(model.residency)!=0u64){
        walk_residency_dependency(names,model.residency,host);
        if(model.maximum!=0u64 && address_bits(model.elements)!=0u64){
            walk_dependency_model(names,model.elements,host);
        }
    }else if(address_bits(model.payloads)!=0u64){
        host.walk(names,DependencyList::Payloads,model.payloads);
    }
}

extern "C" void collect_residency_dependencies(address names,address cursor,DependencyHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.insert)
    requires nonzero(host.model) requires nonzero(host.residency)
    requires nonzero(host.walk) {
    DependencyItem item=host.next(cursor);
    while(item.kind!=DependencyItemKind::End){
        if(item.kind==DependencyItemKind::Reference){
            host.insert(names,item.value);
            host.walk(names,DependencyList::Arguments,item.arguments);
        }else if(item.kind==DependencyItemKind::Model){
            walk_dependency_model(names,item.value,host);
        }else if(item.kind==DependencyItemKind::Residency){
            walk_residency_dependency(names,item.value,host);
        }
        item=host.next(cursor);
    }
}

address residency_work_slot(address work,u64 index) on cpu {
    return unsafe_address(address_bits(work)+index*size_of<ResidencyContractWork>());
}

extern "C" void walk_residency_contracts(address context,ResidencyContractHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.begin) requires nonzero(host.next) {
    handle heap=GetProcessHeap();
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
                    work=capacity==0u64 ? HeapAlloc(heap,4,bytes) : HeapReAlloc(heap,4,work,bytes);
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
    if(capacity!=0u64){HeapFree(heap,0,work);}
}

bool same_residency_condition(address a,address b,ResidencyAlgebraHost host) on cpu
    requires nonzero(host.condition_equal) {
    return address_bits(a)!=0u64 && host.condition_equal(a,b)!=0;
}

extern "C" ChoicePlan choose_residency(address when,address yes,address no,ResidencyAlgebraHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal)
    requires nonzero(host.condition_equal) requires nonzero(host.order) requires nonzero(host.facts) requires nonzero(host.exclusive) {
    let plan=ChoicePlan(ChoiceAction::Select,0u64,0u64,0,0);
    ChoiceFacts facts=host.facts(when);
    if(facts.impossible!=0){plan.action=ChoiceAction::Absent;return plan;}
    if(facts.literal==1){plan.action=ChoiceAction::Yes;return plan;}
    if(facts.literal==0){plan.action=ChoiceAction::No;return plan;}
    if(facts.unconstrained!=0){plan.action=ChoiceAction::Join;return plan;}

    address left_value=yes;
    address right_value=no;
    ResidencyBranch left=host.inspect(left_value).branch;
    ResidencyBranch right=host.inspect(right_value).branch;
    // Projected conditions can overlap. Absorb a repeated condition only
    // when the matching arm already supplies the same source.
    while(true){
        if(same_residency_condition(right.condition,when,host) && host.equal(left_value,right.yes)!=0){
            right_value=right.no;
            plan.no_depth+=1u64;
            right=host.inspect(right_value).branch;
        }else if(same_residency_condition(left.condition,when,host) && host.equal(right_value,left.no)!=0){
            left_value=left.yes;
            plan.yes_depth+=1u64;
            left=host.inspect(left_value).branch;
        }else{
            break;
        }
    }
    bool exclusive=host.exclusive(when)!=0;
    if(exclusive){
        if(same_residency_condition(left.condition,when,host)){
            left_value=left.yes;
            plan.yes_depth+=1u64;
            left=host.inspect(left_value).branch;
        }
        if(same_residency_condition(right.condition,when,host)){
            right_value=right.no;
            plan.no_depth+=1u64;
            right=host.inspect(right_value).branch;
        }
    }
    if(host.equal(left_value,right_value)!=0){
        plan.action=ChoiceAction::Yes;
        return plan;
    }
    if(!exclusive){return plan;}

    // Only exclusive branches can move ahead of the current condition.
    address first=unsafe_address(0u64);
    if(address_bits(left.condition)!=0u64 && host.order(left.condition,when)<0 && host.exclusive(left.condition)!=0){
        first=left.condition;
    }
    if(address_bits(right.condition)!=0u64 && host.order(right.condition,when)<0
        && (address_bits(first)==0u64 || host.order(right.condition,first)<0)
        && host.exclusive(right.condition)!=0){
        first=right.condition;
    }
    if(address_bits(first)!=0u64){
        plan.split_yes=u32(same_residency_condition(left.condition,first,host));
        plan.split_no=u32(same_residency_condition(right.condition,first,host));
    }
    return plan;
}

extern "C" JoinPlan join_residency(address left,address right,ResidencyAlgebraHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal)
    requires nonzero(host.condition_equal) requires nonzero(host.order) requires nonzero(host.exclusive) requires nonzero(host.empty) {
    let null=unsafe_address(0u64);
    let plan=JoinPlan(JoinAction::Keep,0,null,right,right);
    if(host.equal(left,right)!=0){return plan;}
    ResidencyCheckNode a=host.inspect(left);
    ResidencyCheckNode b=host.inspect(right);
    bool left_selected=address_bits(a.branch.condition)!=0u64;
    bool right_selected=address_bits(b.branch.condition)!=0u64;
    bool left_origins=address_bits(a.origins)!=0u64;
    bool right_origins=address_bits(b.origins)!=0u64;
    if(!right_selected && !right_origins){return plan;}
    if(!left_selected && !left_origins){plan.action=JoinAction::Copy;return plan;}
    if(left_origins && right_origins){
        plan.action=host.empty(a.origins)!=0 || host.empty(b.origins)!=0 ? JoinAction::Clear : JoinAction::Extend;
        return plan;
    }

    plan.action=JoinAction::Select;
    if(left_selected && (!right_selected || host.order(a.branch.condition,b.branch.condition)<=0)){
        plan.split_left=1;
        plan.condition=a.branch.condition;
        // An overlapping right selection remains a whole value in both arms.
        if(same_residency_condition(b.branch.condition,plan.condition,host) && host.exclusive(plan.condition)!=0){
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

extern "C" void collect_query_value_key(address context,QueryValuePath visit,QueryValueKeyHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.branch) requires nonzero(host.collect) {
    ResidencyCheckNode shape=host.inspect(visit.value);
    if(address_bits(shape.branch.condition)!=0u64){
        host.branch(context,QueryValuePath(shape.branch.yes,visit.path),shape.branch.condition,1);
        host.branch(context,QueryValuePath(shape.branch.no,visit.path),shape.branch.condition,0);
    }else if(address_bits(shape.origins)!=0u64){
        host.collect(context,shape.origins,visit.path);
    }
}

extern "C" void collect_query_origin_keys(address context,address cursor,address wanted,QueryOriginKeyHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.matches) requires nonzero(host.append) {
    ResidencyOriginItem origin=host.next(cursor);
    while(origin.kind!=ResidencyOriginKind::End){
        if(origin.kind==ResidencyOriginKind::Input){
            bool retain=address_bits(wanted)!=0u64 && host.matches(wanted,origin.value)!=0;
            host.append(context,KeyOriginProjection::Input,retain ? origin.value : address());
        }else if(origin.kind==ResidencyOriginKind::Output){
            host.append(context,KeyOriginProjection::Output,origin.value);
        }else{
            host.append(context,KeyOriginProjection::Concrete,origin.value);
        }
        origin=host.next(cursor);
    }
}

extern "C" void walk_resource_paths(address context,AvailabilityNode node,EmptyElements empty,ResourcePathHost host) on cpu
    requires nonzero(host.dataset) requires nonzero(host.maximum)
    requires nonzero(host.element) requires nonzero(host.field) requires nonzero(host.edge) {
    if(node.kind==AvailabilityKind::Dataset){
        host.dataset(context,node.model);
        if(host.maximum(node.model)==0){
            if(empty==EmptyElements::Record){host.edge(context,PathPart::Elements,0u64,address());}
        }else{
            address child=host.element(node.model);
            if(child!=address()){host.edge(context,PathPart::Elements,0u64,child);}
        }
        return;
    }
    u64 field=0u64;
    while(field<node.fields){
        address child=host.field(node.model,field);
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
    if(depth>=limit-header){abort();return address();}
    let prefix=header+depth+1u64;
    address cursor=tail;
    usize words=0u64;
    while(cursor!=address()){
        let part=unsafe_position<ResourceOutputSegment>(cursor);
        if(part.count>limit-prefix-words){abort();return address();}
        words+=part.count;
        cursor=part.parent;
    }
    let path=HeapAlloc(GetProcessHeap(),0,(prefix+words)*size_of<usize>());
    if(path==address()){abort();return address();}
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
        if(part.count!=0u64){RtlMoveMemory(return_path_word(records,words),part.fields,part.count*size_of<usize>());}
        cursor=part.parent;
    }
    return path;
}

extern "C" void retain_resource_output_path(address path) on cpu {
    if(path==address()){return;}
    let previous=atomic_add(unsafe_position<atomic<u64>>(path),1u64,relaxed);
    if(previous>9223372036854775807u64){abort();}
}

extern "C" void release_resource_output_path(address path) on cpu {
    if(path!=address()&&atomic_sub(unsafe_position<atomic<u64>>(path),1u64,acq_rel)==1u64){
        HeapFree(GetProcessHeap(),0,path);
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
    RtlMoveMemory(output,source,size_of<BorrowCallOutputStorage>());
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
        handle heap = GetProcessHeap();
        address words = paths.words == address()
            ? HeapAlloc(heap, 0, bytes) : HeapReAlloc(heap, 0, paths.words, bytes);
        if (words == address()) { abort(); }
        paths.words = words;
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
    if (paths.words != address()) { HeapFree(GetProcessHeap(), 0, paths.words); }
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
    if (paths.words != address()) { HeapFree(GetProcessHeap(), 0, paths.words); }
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

extern "C" u32 resolve_output_availability(address source,address value,OutputAvailabilityHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.present)
    requires nonzero(host.maximum) requires nonzero(host.element)
    requires nonzero(host.field) requires nonzero(host.discard) {
    AvailabilityNode node=host.inspect(value);
    if(node.kind==AvailabilityKind::Dataset){
        if(host.present(source,node.model)==0){return 0;}
        if(host.maximum(node.model)!=0){
            address element=host.element(node.model);
            if(address_bits(element)!=0u64){resolve_output_availability(source,element,host);}
        }
        return 1;
    }

    u32 available=1;
    u64 index=0u64;
    while(index<node.fields){
        address field=host.field(node.model,index);
        if(address_bits(field)!=0u64 && resolve_output_availability(source,field,host)==0){
            if(node.kind==AvailabilityKind::Variant){host.discard(node.model,index);}
            else{available=0;}
        }
        index+=1u64;
    }
    return available;
}

extern "C" u32 bind_residency(ResidencyBinding visit,address value,ResidencyBindingHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.choice) requires nonzero(host.origins) {
    ResidencyCheckNode node=host.inspect(value);
    if(address_bits(node.branch.condition)!=0u64){return host.choice(visit,node.branch);}
    if(address_bits(node.origins)!=0u64){return host.origins(visit,node.origins);}
    return 0;
}

extern "C" u32 bind_residency_origins(ResidencyBinding visit,address iterator,u64 count,ResidencyBindingOriginsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.bound) requires nonzero(host.unknown)
    requires nonzero(host.input) requires nonzero(host.output) requires nonzero(host.concrete) {
    if(count==0u64){
        if(visit.materialize!=0){host.unknown(visit.result);}
        return 1;
    }
    ResidencyOriginItem origin=host.next(iterator);
    if(visit.materialize==0 && count==1u64){
        if(origin.kind==ResidencyOriginKind::Input){return host.input(visit,origin.value);}
        return 1;
    }
    while(origin.kind!=ResidencyOriginKind::End){
        if(origin.kind==ResidencyOriginKind::Input){host.input(visit,origin.value);}
        else if(origin.kind==ResidencyOriginKind::Output){host.output(visit,origin.value);}
        else{host.concrete(visit.result,origin.value);}
        origin=host.next(iterator);
    }
    return host.bound(visit.result);
}

extern "C" void check_loop_residency(address context, LoopCheckHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.begin) requires nonzero(host.collect)
    requires nonzero(host.rewind) requires nonzero(host.compare) {
    address edge = host.next(context);
    if (edge == address()) { return; }

    host.begin(context);
    while (edge != address()) {
        if (host.collect(context, edge) == 0) { return; }
        edge = host.next(context);
    }

    host.rewind(context);
    edge = host.next(context);
    while (edge != address()) {
        if (host.compare(context, edge) == 0) { return; }
        edge = host.next(context);
    }
}

extern "C" void refine_loop_residency(address required,address value,LoopRefineHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.branch) requires nonzero(host.origins) {
    LoopRefineNode node=host.inspect(value);
    if(node.condition!=address()){host.branch(required,value,node);}
    else if(node.origins!=address()){host.origins(required,value,node.origins);}
}

extern "C" void refine_loop_origins(address context,LoopRefineOriginsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.empty) requires nonzero(host.apply) requires nonzero(host.merge) {
    LoopRefineOrigin origin=host.next(context);
    if(origin.present==0){host.empty(context);return;}
    while(origin.present!=0){
        if(origin.requirements!=address()){host.apply(context,origin.requirements);}
        host.merge(context);
        origin=host.next(context);
    }
}

extern "C" RequirementAdmission admit_residency_requirement(address path, u32 target, address cursor,
    RequirementAdmissionHost host) on cpu requires nonzero(host.possible) requires nonzero(host.next_group)
    requires nonzero(host.next_condition) requires nonzero(host.overlaps) {
    if (host.possible(path) == 0) { return RequirementAdmission::Inactive; }
    RequirementGroup group = host.next_group(cursor);
    while (group.present != 0) {
        if (group.target != target) {
            address condition = host.next_condition(cursor);
            while (condition != address()) {
                if (host.overlaps(path, condition) != 0) { return RequirementAdmission::Conflict; }
                condition = host.next_condition(cursor);
            }
        }
        group = host.next_group(cursor);
    }
    return RequirementAdmission::Accept;
}

extern "C" u32 check_residency_query_guards(address context,address cursor,ResidencyGuard first,ResidencyQueryGuardsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.check) {
    ResidencyGuard guard=first;
    while(true){
        if(host.check(context,guard)==0){return 0;}
        guard=host.next(cursor);
        if(guard.condition==address()){return 1;}
    }
}

extern "C" void refine_loop_guards(address value,address cursor,LoopRefineGuardsHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.select) {
    ResidencyGuard guard=host.next(cursor);
    while(guard.condition!=address()){
        host.select(value,guard);
        guard=host.next(cursor);
    }
}

extern "C" void normalize_residency_value(address normal,address residency,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.condition) requires nonzero(host.origins) {
    let node = host.project(residency);
    if (node.condition != address()) {
        host.condition(normal,node.condition);
        normalize_residency_value(normal,node.yes,host);
        normalize_residency_value(normal,node.no,host);
    } else if (node.origins != address()) {
        host.origins(normal,node.origins);
    }
}

extern "C" void normalize_residency_arguments(address normal,address cursor,
    cfn<address,address> next,ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(host.project) requires nonzero(host.condition) requires nonzero(host.origins) {
    address value = next(cursor);
    while (value != address()) {
        normalize_residency_value(normal,value,host);
        value = next(cursor);
    }
}

void normalize_residency_model(address normal,ResidencyNormalizationModel model,ResidencyNormalizationHost host) on cpu
    requires nonzero(host.arguments) requires nonzero(host.bindings) {
    host.arguments(normal,model.arguments);
    host.bindings(normal,model.bindings);
}

extern "C" void normalize_residency_origins(address normal,address cursor,
    cfn<ResidencyNormalizationOrigin,address> next,cfn<void,address> publish,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(next) requires nonzero(publish) requires nonzero(host.arguments) requires nonzero(host.bindings) {
    ResidencyNormalizationOrigin origin = next(cursor);
    while (origin.present != 0) {
        if (origin.model.arguments != address()) { normalize_residency_model(normal,origin.model,host); }
        publish(cursor);
        origin = next(cursor);
    }
}

extern "C" void normalize_residency_calls(address normal,address calls,u64 count,u64 stride,
    cfn<ResidencyNormalizationCall,address> project,cfn<void,address,address> clause,
    ResidencyNormalizationHost host) on cpu
    requires nonzero(project) requires nonzero(clause) requires nonzero(host.arguments) requires nonzero(host.bindings) {
    u64 index = 0u64;
    while (index < count) {
        let call = project(unsafe_address(address_bits(calls)+index*stride));
        normalize_residency_model(normal,call.model,host);
        clause(normal,call.path);
        index += 1u64;
    }
}
