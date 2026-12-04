module bootstrap.task_parameters;
import bootstrap.names;

struct Walk {
    address root; usize input; usize argument;
    usize parent; usize first; u32 nested;
};
struct TaskPlan { TaskSlots slots; PlanLayout layout; usize count; };

usize component_at(address root,u32 offset,cfn<u32,address,usize> word) on cpu requires nonzero(word) {
    usize component=0u64;
    while (word(root,component)!=offset) { component+=1u64; }
    return component;
}

void plan_field(address task,u32 offset,read Walk walk,address output,inout TaskPlan plan,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.grow)
    requires nonzero(host.same_type) requires nonzero(host.initialize_type)
    requires nonzero(host.word) requires nonzero(host.result) {
    let result=host.result(task);
    let component=component_at(walk.root,offset,host.word);
    let input=walk.nested==0 ? walk.input+component : walk.input;
    let proposed=Slot(input,walk.argument,walk.parent,component,walk.nested);
    usize index=walk.first;
    while(index<plan.count){
        let row_bits=address_bits(plan.slots.data)+index*plan.layout.stride;
        let existing=unsafe_position<Slot>(unsafe_address(row_bits));
        if(existing.input==proposed.input && existing.nested==proposed.nested
            && (proposed.nested==0 || (existing.parent==proposed.parent && existing.component==proposed.component))
            && host.same_type(unsafe_address(row_bits+plan.layout.result),result)!=0){return;}
        index+=1u64;
    }
    let parent=plan.count;
    if (parent==plan.slots.capacity) {
        plan.slots=host.grow(output,parent);
    }
    let row_bits=address_bits(plan.slots.data)+parent*plan.layout.stride;
    unsafe_position<Slot>(unsafe_address(row_bits))=proposed;
    host.initialize_type(unsafe_address(row_bits+plan.layout.result),result);
    plan.count+=1u64;
    let child=Walk(result,input,walk.argument,parent,parent+1u64,1);
    walk_fields(result,0,child,output,plan,host);
}

void walk_fields(address ty,u32 offset,read Walk walk,address output,inout TaskPlan plan,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.grow)
    requires nonzero(host.same_type) requires nonzero(host.initialize_type)
    requires nonzero(host.word) requires nonzero(host.result) {
    let shape=field_shape(ty,host.fields,FieldSelection::Task);
    if(shape.branch==FieldBranch::Leaf){plan_field(ty,offset,walk,output,plan,host);return;}
    usize index=0u64;
    while(index<shape.count){
        let part=field_part(ty,shape,index,host.fields);
        walk_fields(part.value,offset+part.offset,walk,output,plan,host);
        index+=1u64;
    }
}

extern "C" PlanCounts plan_parameters(address output,address arguments,usize start,PlanLayout layout,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.next) requires nonzero(host.grow)
    requires nonzero(host.same_type) requires nonzero(host.initialize_type)
    requires nonzero(host.word) requires nonzero(host.result) {
    TaskPlan plan=TaskPlan(TaskSlots(address(),0u64),layout,0u64);
    usize input=start;
    usize argument=0u64;
    while(true){
        let source=host.next(arguments);
        if(address_bits(source.type)==0u64 && source.width==0u64){return PlanCounts(input,plan.count);}
        if(address_bits(source.type)!=0u64){
            let walk=Walk(source.type,input,argument,0u64,plan.count,0);
            walk_fields(source.type,0,walk,output,plan,host);
        }
        input+=source.width;
        argument+=1u64;
    }
}

struct Components { TaskSlots slots; usize count; };

address component_slot(address data,usize index) on cpu {
    return unsafe_address(address_bits(data)+index*size_of<usize>());
}

void collect_components(address value,u32 offset,address root,address output,inout Components components,ComponentHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.word) requires nonzero(host.grow) {
    let shape=field_shape(value,host.fields,FieldSelection::Task);
    if (shape.branch==FieldBranch::Leaf) {
        let component=component_at(root,offset,host.word);
        if (components.count==components.slots.capacity) {
            components.slots=host.grow(output,components.count);
        }
        unsafe_position<usize>(component_slot(components.slots.data,components.count))=component;
        components.count+=1u64;
        return;
    }
    usize index=0u64;
    while (index<shape.count) {
        let part=field_part(value,shape,index,host.fields);
        collect_components(part.value,offset+part.offset,root,output,components,host);
        index+=1u64;
    }
}

extern "C" bool earlier_component(address left,address right,address unused) on cpu {
    return unsafe_position<usize>(left)<unsafe_position<usize>(right);
}

extern "C" usize task_components(address root,address output,ComponentHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.word) requires nonzero(host.grow) {
    Components components=Components(TaskSlots(address(),0u64),0u64);
    collect_components(root,0,root,output,components,host);
    let data=components.slots.data;
    sort_rows<usize>(data,components.count,address(),c_function(earlier_component));
    usize previous=0u64;
    usize unique=0u64;
    usize index=0u64;
    while (index<components.count) {
        let item=unsafe_position<usize>(component_slot(data,index));
        if (unique==0u64 || item!=previous) {
            unsafe_position<usize>(component_slot(data,unique))=item;
            previous=item;
            unique+=1u64;
        }
        index+=1u64;
    }
    return unique;
}
