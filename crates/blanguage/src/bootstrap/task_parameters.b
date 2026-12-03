module bootstrap.task_parameters;

struct Walk {
    address rows; address root; usize input; usize argument;
    usize parent; usize first; u32 nested;
};

void plan_field(address task,u32 offset,read Walk walk,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.length) requires nonzero(host.slot)
    requires nonzero(host.same_type) requires nonzero(host.append)
    requires nonzero(host.word) requires nonzero(host.result) {
    let result=host.result(task);
    usize component=0u64;
    while(host.word(walk.root,component)!=offset){component+=1u64;}
    let input=walk.nested==0 ? walk.input+component : walk.input;
    let proposed=Slot(input,walk.argument,walk.parent,component,walk.nested);
    let end=host.length(walk.rows);
    usize index=walk.first;
    while(index<end){
        let existing=host.slot(walk.rows,index);
        if(existing.input==proposed.input && existing.nested==proposed.nested
            && (proposed.nested==0 || (existing.parent==proposed.parent && existing.component==proposed.component))
            && host.same_type(walk.rows,index,result)!=0){return;}
        index+=1u64;
    }
    let parent=host.append(walk.rows,proposed,result);
    let child=Walk(walk.rows,result,input,walk.argument,parent,parent+1u64,1);
    walk_fields(result,0,child,host);
}

void walk_fields(address ty,u32 offset,read Walk walk,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.length) requires nonzero(host.slot)
    requires nonzero(host.same_type) requires nonzero(host.append)
    requires nonzero(host.word) requires nonzero(host.result) {
    let shape=field_shape(ty,host.fields,FieldSelection::Task);
    if(shape.branch==FieldBranch::Leaf){plan_field(ty,offset,walk,host);return;}
    usize index=0u64;
    while(index<shape.count){
        let part=field_part(ty,shape,index,host.fields);
        walk_fields(part.value,offset+part.offset,walk,host);
        index+=1u64;
    }
}

extern "C" usize plan_parameters(address rows,address arguments,usize start,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.next) requires nonzero(host.length)
    requires nonzero(host.slot) requires nonzero(host.same_type) requires nonzero(host.append)
    requires nonzero(host.word) requires nonzero(host.result) {
    usize input=start;
    usize argument=0u64;
    while(true){
        let source=host.next(arguments);
        if(address_bits(source.type)==0u64 && source.width==0u64){return input;}
        if(address_bits(source.type)!=0u64){
            let walk=Walk(rows,source.type,input,argument,0u64,host.length(rows),0);
            walk_fields(source.type,0,walk,host);
        }
        input+=source.width;
        argument+=1u64;
    }
}
