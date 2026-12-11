module bootstrap.task_parameters;
import blink.windows.native_rows;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.compiled_task_inputs;
import bootstrap.output_bindings;
import bootstrap.integer_ranges;
import bootstrap.call_execution;
import codec.builtin_type;
import codec.ir_dataflow;
import codec.type_layout;
import codec.scalar_ranges;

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

struct PlanInput { usize input; usize argument; };

void plan_argument(Input source,inout PlanInput cursor,address output,inout TaskPlan plan,PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.grow)
    requires nonzero(host.same_type) requires nonzero(host.initialize_type)
    requires nonzero(host.word) requires nonzero(host.result) {
    if(source.type!=address()){
        let walk=Walk(source.type,cursor.input,cursor.argument,0u64,plan.count,0);
        walk_fields(source.type,0,walk,output,plan,host);
    }
    cursor.input+=source.width;
    cursor.argument+=1u64;
}

extern "C" PlanCounts plan_parameters(address output,address arguments,usize count,usize start,PlanLayout layout,
    PlanHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.grow)
    requires nonzero(host.same_type) requires nonzero(host.initialize_type)
    requires nonzero(host.word) requires nonzero(host.result) {
    TaskPlan plan=TaskPlan(TaskSlots(address(),0u64),layout,0u64);
    PlanInput cursor=PlanInput(start,0u64);
    usize index=0u64;
    while(index<count){
        let source=unsafe_position<Input>(unsafe_address(address_bits(arguments)+index*size_of<Input>()));
        plan_argument(source,cursor,output,plan,host);
        index+=1u64;
    }
    return PlanCounts(cursor.input,plan.count);
}

struct Components { TaskSlots slots; usize count; };

address component_slot(address data,usize index) on cpu {
    return unsafe_address(address_bits(data)+index*size_of<usize>());
}

struct ComponentHost {
    FieldHost fields;
    cfn<u32,address,usize> word;
    cfn<TaskSlots,address,usize> grow;
};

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

extern "C" usize task_components(address root,address output,FieldHost fields,
    cfn<u32,address,usize> word,cfn<TaskSlots,address,usize> grow) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child)
    requires nonzero(fields.part) requires nonzero(word) requires nonzero(grow) {
    Components components=Components(TaskSlots(address(),0u64),0u64);
    collect_components(root,0,root,output,components,ComponentHost(fields,word,grow));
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

struct WaitWordCell { OrderedNode node; WaitWord word; };

extern "C" i32 compare_wait_words(address left,address right) on cpu {
    let a=unsafe_position<WaitWord>(left);
    let b=unsafe_position<WaitWord>(right);
    if (a.offset!=b.offset) { return a.offset<b.offset ? i32(-1) : i32(1); }
    return i32(a.scalar)-i32(b.scalar);
}

WaitWord wait_word(Span components,usize index,Host ir) on cpu requires nonzero(ir.inspect) {
    let word=ir.inspect(node_at(components,index,N_COMPONENT));
    return WaitWord(u32(word.a),u8(word.c));
}

extern "C" WaitExtent merge_wait_layout(address inputs,usize count,address output,WaitExtent original,
    Host ir,cfn<void,address,WaitWord> append) on cpu
    requires nonzero(ir.inspect) requires nonzero(append) {
    WaitExtent extent=original;
    OrderedTree words=OrderedTree(address(),0u64,0u64,0u64);
    let tree=address_of(words);
    let stride=size_of<WaitWordCell>();
    usize index=0u64;
    while (index<count) {
        let input=unsafe_position<WaitInput>(unsafe_address(address_bits(inputs)+index*size_of<WaitInput>()));
        let layout=ir.inspect(input.type);
        extent.size=max(extent.size,input.offset+u32(layout.a));
        extent.alignment=max(extent.alignment,u32(layout.b));
        usize component=0u64;
        while (component<layout.second.count) {
            let relative=wait_word(layout.second,component,ir);
            let word=WaitWord(input.offset+relative.offset,relative.scalar);
            let found=ordered_tree_seek(tree,stride,address_of(word),c_function(compare_wait_words));
            if (found.entry==address()) {
                let entry=ordered_tree_insert_slot(tree,stride,found.parent,found.order);
                unsafe_position<WaitWord>(entry)=word;
            }
            component+=1u64;
        }
        index+=1u64;
    }
    FactCursor cursor=ordered_tree_cursor(tree,stride);
    address entry=ordered_tree_step(tree,stride,address_of(cursor),0);
    while (entry!=address()) {
        append(output,unsafe_position<WaitWord>(entry));
        entry=ordered_tree_step(tree,stride,address_of(cursor),0);
    }
    fact_tree_clear(tree);
    return extent;
}

extern "C" usize task_return_index(address components,usize count,usize component) on cpu {
    usize first=0u64;
    usize end=count;
    while (first<end) {
        let middle=first+(end-first)/2u64;
        let value=unsafe_position<usize>(component_slot(components,middle));
        if (value==component) { return middle; }
        if (value<component) { first=middle+1u64; }
        else { end=middle; }
    }
    return count;
}

const usize COMPLETION_HEADER_WORDS=3u64;

usize component_word(Span fields,WaitWord word,Host ir) on cpu requires nonzero(ir.inspect) {
    usize index=0u64;
    while(index<fields.count) {
        let current=wait_word(fields,index,ir);
        if(current.offset==word.offset && current.scalar==word.scalar) { return index; }
        index+=1u64;
    }
    return fields.count;
}

extern "C" usize completion_word(Node layout,WaitWord word,Host ir) on cpu requires nonzero(ir.inspect) {
    return component_word(ir.inspect(layout).second,word,ir);
}

extern "C" usize project_completion_slots(Node containing,address slots,Node nested,
    u32 base,address projected,Host ir) on cpu requires nonzero(ir.inspect) {
    let output=ir.inspect(containing).second;
    let input=ir.inspect(nested).second;
    usize index=0u64;
    while(index<input.count) {
        let word=wait_word(input,index,ir);
        let entry=component_word(output,WaitWord(base+word.offset,word.scalar),ir);
        if(entry==output.count) { return index; }
        unsafe_position<usize>(component_slot(projected,index))=unsafe_position<usize>(component_slot(slots,entry));
        index+=1u64;
    }
    return index;
}

extern "C" usize completion_return_index(usize result_count,address components,
    usize count,usize component) on cpu {
    let index=task_return_index(components,count,component);
    return index==count ? 0xffffffffffffffffu64 : COMPLETION_HEADER_WORDS+result_count+index;
}

void store_completion_word(address slots,usize index,u32 value,NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let reg=emit_constant(code,NATIVE_U32,u64(value));
    write_local(code.output,OP_STORE_LOCAL,unsafe_position<usize>(component_slot(slots,index)),reg);
    code.emit(code.context,code.output);
}

extern "C" void initialize_completion(address slots,u32 status,u32 size,u32 payload,NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    store_completion_word(slots,0u64,status,code);
    store_completion_word(slots,1u64,size,code);
    store_completion_word(slots,2u64,payload,code);
}

extern "C" void read_completion(Node layout,usize count,address slots,address registers,address context,
    Host ir,cfn<usize,address,u8,u32> indexed,NativeEmitter code) on cpu
    requires nonzero(ir.inspect) requires nonzero(indexed)
    requires nonzero(code.reg) requires nonzero(code.emit) {
    let fields=ir.inspect(layout).second;
    usize index=0u64;
    while(index<count) {
        let word=wait_word(fields,index,ir);
        usize reg=0u64;
        if(slots==address()){
            reg=indexed(context,word.scalar,word.offset);
        }else{
            reg=code.reg(code.context,word.scalar);
            write_local(code.output,OP_LOAD_LOCAL,reg,unsafe_position<usize>(component_slot(slots,COMPLETION_HEADER_WORDS+index)));
            code.emit(code.context,code.output);
        }
        unsafe_position<usize>(component_slot(registers,index))=reg;
        index+=1u64;
    }
}

PacketField format_packet_field(PacketPlacement placement,usize arg_index,
    PacketFieldMode mode,bool dataset,usize ordinal) on cpu {
    array<u8,48> buf=array<u8,48>(u8(0));
    u32 len=0;
    if(mode==PacketFieldMode::Read){
        let p="read:";
        for(i in 0..5){buf[i]=p[i];}
        len=5;
    }else if(mode==PacketFieldMode::OwnedPosition){
        let p="owned-reference:";
        for(i in 0..16){buf[i]=p[i];}
        len=16;
    }else if(dataset){
        let p="borrow:dataset:";
        for(i in 0..15){buf[i]=p[i];}
        len=15;
        if(mode==PacketFieldMode::ReadDataset){
            let a="read:";
            for(i in 0..5){buf[15+i]=a[i];}
            len=20;
        }else if(mode==PacketFieldMode::WriteDataset){
            let a="write:";
            for(i in 0..6){buf[15+i]=a[i];}
            len=21;
        }else{
            let a="inout:";
            for(i in 0..6){buf[15+i]=a[i];}
            len=21;
        }
    }
    array<u8,20> digits=array<u8,20>(u8(0));
    usize value=ordinal;
    u32 start=19;
    for(index in 0..20){
        start=19-index;
        digits[start]=u8(48u64+value%10u64);
        value/=10u64;
        if(value==0u64){break;}
    }
    u32 count=20-start;
    for(i in 0..20){
        if(i>=count){break;}
        u32 dst=len+i;
        u32 src=start+i;
        if(dst<48 && src<20){buf[dst]=digits[src];}
    }
    return PacketField(placement,arg_index,u32(dataset),len+count,buf);
}

const usize NO_LAUNCH_GUARD=0xffffffffffffffffu64;
struct LaunchGuardRow { usize parameter; usize index; };
struct LaunchGuardCell { OrderedNode node; LaunchGuardRow guard; };

extern "C" i32 compare_launch_guards(address left,address right) on cpu {
    let a=unsafe_position<LaunchGuardRow>(left).parameter;
    let b=unsafe_position<LaunchGuardRow>(right).parameter;
    return a==b ? i32(0) : a<b ? i32(-1) : i32(1);
}

PacketFieldMode packet_field_mode(PacketArgument argument,bool owns_position) on cpu {
    if(owns_position){return PacketFieldMode::OwnedPosition;}
    if(argument.element!=address()){
        if(argument.dataset_access==CallAccess::Read){return PacketFieldMode::ReadDataset;}
        if(argument.dataset_access==CallAccess::Write){return PacketFieldMode::WriteDataset;}
        return PacketFieldMode::InOutDataset;
    }
    return argument.borrowed!=0 ? PacketFieldMode::Read : PacketFieldMode::Value;
}

WaitExtent pack_arguments(address arguments,usize argument_count,address out_fields,inout usize field,
    Node reference,Host ir,address ranks,
    address output,inout PlanInput cursor,inout TaskPlan plan,PlanHost planning) on cpu
    requires nonzero(ir.inspect)
    requires nonzero(planning.fields.types.inspect) requires nonzero(planning.fields.types.child)
    requires nonzero(planning.fields.part) requires nonzero(planning.grow)
    requires nonzero(planning.same_type) requires nonzero(planning.initialize_type)
    requires nonzero(planning.word) requires nonzero(planning.result) {
    let frame_name="__blink_frame";
    let frame_bytes=NameBytes(address_of(frame_name[0]),13u64);
    WaitExtent extent=WaitExtent(0,1);
    usize dataset=0u64;
    usize arg_index=0u64;
    while(arg_index<argument_count) {
        let argument=unsafe_position<PacketArgument>(unsafe_address(address_bits(arguments)+arg_index*size_of<PacketArgument>()));
        let value=ir.inspect(argument.value);
        let position=value.tag==1;
        let ty=ir.inspect(position ? reference : value.right);
        let frame=!position && compare_name(NameBytes(ty.first.data,ty.first.count),frame_bytes)==i32(0);
        if(frame && cursor.argument==0u64){cursor.input=0u64;}
        let source=position ? Input(address(),2u64) : Input(value.right.data,ty.second.count);
        plan_argument(source,cursor,output,plan,planning);
        if(frame){ arg_index+=1u64; continue; }
        let alignment=u32(ty.b);
        if(alignment==0) { return WaitExtent(0,0); }
        let placement=place(extent.size,extent.alignment,u32(ty.a),alignment);
        if(placement.end>0xffffffffu64) { return WaitExtent(0,0); }
        extent=WaitExtent(u32(placement.end),placement.alignment);
        let resource=position?value.first.data:argument.element;
        let access=position?u32(value.a):u32(argument.dataset_access);
        let write=access==u32(CallAccess::Write);
        let writable=write || access==u32(CallAccess::InOut) || access==u32(CallAccess::Atomic);
        let owns_position=position && writable
            && contains(resource,Property::Resources,planning.fields.types)!=0;
        let mode=packet_field_mode(argument,owns_position);
        let borrowed=mode==PacketFieldMode::ReadDataset || mode==PacketFieldMode::WriteDataset || mode==PacketFieldMode::InOutDataset;
        let ordinal=borrowed ? dataset : field;
        let cleanup=writable && argument.parameter!=NO_LAUNCH_GUARD && (position
            ? contains(resource,Property::Dataset,planning.fields.types)!=0
            : borrowed && contains(resource,Property::Resources,planning.fields.types)!=0);
        usize guard=NO_LAUNCH_GUARD;
        if(cleanup && (position || write)) {
            let key=LaunchGuardRow(argument.parameter,0u64);
            let found=ordered_tree_seek(ranks,size_of<LaunchGuardCell>(),address_of(key),c_function(compare_launch_guards));
            if(found.entry!=address()) { guard=unsafe_position<LaunchGuardRow>(found.entry).index; }
        }
        unsafe_position<PacketField>(unsafe_address(address_bits(out_fields)+field*size_of<PacketField>()))=
            format_packet_field(PacketPlacement(u32(placement.offset),u32(cleanup),field,guard),arg_index,mode,borrowed,ordinal);
        field+=1u64;
        if(borrowed) { dataset+=1u64; }
        arg_index+=1u64;
    }
    let alignment=extent.alignment;
    if(alignment==0) { return WaitExtent(0,0); }
    let size=natural_size(extent.size,alignment);
    return size>0xffffffffu64 ? WaitExtent(0,0) : WaitExtent(u32(size),extent.alignment);
}

extern "C" PackedArguments pack_task_arguments(address arguments,usize argument_count,address out_fields,
    address guards,usize guard_count,Node reference,Host ir,
    address output,PlanLayout layout,PlanHost planning) on cpu
    requires nonzero(ir.inspect)
    requires nonzero(planning.fields.types.inspect) requires nonzero(planning.fields.types.child)
    requires nonzero(planning.fields.part) requires nonzero(planning.grow)
    requires nonzero(planning.same_type) requires nonzero(planning.initialize_type)
    requires nonzero(planning.word) requires nonzero(planning.result) {
    OrderedTree ranks=OrderedTree(address(),0u64,0u64,0u64);
    let tree=address_of(ranks);
    let stride=size_of<LaunchGuardCell>();
    usize index=0u64;
    while(index<guard_count) {
        let guard=unsafe_position<LaunchGuard>(unsafe_address(address_bits(guards)+index*size_of<LaunchGuard>()));
        if(guard.applicable!=0) {
            let row=LaunchGuardRow(guard.parameter,index);
            let found=ordered_tree_seek(tree,stride,address_of(row),c_function(compare_launch_guards));
            let data=found.entry==address()
                ? ordered_tree_insert_slot(tree,stride,found.parent,found.order) : found.entry;
            unsafe_position<LaunchGuardRow>(data)=row;
        }
        index+=1u64;
    }
    TaskPlan plan=TaskPlan(TaskSlots(address(),0u64),layout,0u64);
    PlanInput cursor=PlanInput(2u64,0u64);
    usize fields=0u64;
    let extent=pack_arguments(arguments,argument_count,out_fields,fields,reference,ir,tree,output,cursor,plan,planning);
    fact_tree_clear(tree);
    return PackedArguments(extent,PlanCounts(cursor.input,plan.count),fields);
}

extern "C" u64 layout_launch_outputs(LaunchOutputSpace space,address owners,usize count,
    address out_placements) on cpu requires nonzero(space.alignment) {
    u32 tail=space.tail;
    usize index=0u64;
    while(index<count) {
        let owner_count=unsafe_position<u64>(unsafe_address(address_bits(owners)+index*size_of<u64>()));
        let slot=unsafe_address(address_bits(out_placements)+index*size_of<LaunchOutputPlacement>());
        if(owner_count!=~0u64) {
            let begin=natural_size(tail,space.alignment);
            if(begin>0xffffffffu64 || owner_count>0xffffffffu64) { return 0x100000000u64; }
            let width=u64(space.width)*owner_count;
            if(width>0xffffffffu64-begin) { return 0x100000000u64; }
            tail=u32(begin+width);
            unsafe_position<LaunchOutputPlacement>(slot)=LaunchOutputPlacement(u32(begin),1);
        } else {
            unsafe_position<LaunchOutputPlacement>(slot)=LaunchOutputPlacement(0,0);
        }
        index+=1u64;
    }
    return u64(tail);
}

SnapshotOperand snapshot_integer(u64 bits,u32 present) on cpu {
    let unused=NumericIdentity(IdentityKind::Register,0u64,0u64,0u64);
    return SnapshotOperand(make_key_operand(NumericOperand(OperandKind::Constant,unused,BuiltinScalar::U32,bits)),present);
}

extern "C" CallIndexInput read_task_snapshot_index(address input,address identity) on cpu {
    return unsafe_position<CallIndexInput>(input);
}

SnapshotOperand bind_task_snapshot_argument(SnapshotOperand operand,address context,u32 preserve_unbound,
    cfn<TaskSnapshotArgument,address,address> find) on cpu requires nonzero(find) {
    let identity=unsafe_address(address_bits(address_of(operand.value.first)));
    let argument=find(context,identity);
    if(argument.exists==0) {
        return preserve_unbound!=0 ? operand : snapshot_integer(0u64,0);
    }
    let range=argument.count==0u64 ? BitRange(0u64,0u64) : unsafe_position<BitRange>(argument.ranges);
    let query=CallIndexInput(range.lower,range.upper,argument.count,argument.symbolic);
    let zero=IntegerWide(0u64,0u64);
    let mapped=bind_call_index(address_of(query),identity,CallIndexAffine(0,zero,zero),
        c_function(read_task_snapshot_index));
    if(mapped.kind==CallIndexKind::Identity) {
        let target=unsafe_address(address_bits(address_of(argument.identity)));
        let value=NumericOperand(OperandKind::Value,capture_key_identity(target),BuiltinScalar::U32,0u64);
        return SnapshotOperand(make_key_operand(value),1);
    }
    if(mapped.kind==CallIndexKind::Constant) { return snapshot_integer(mapped.bits,1); }
    return snapshot_integer(0u64,0);
}

extern "C" void bind_task_snapshot_arguments(address snapshots,address context,u32 preserve_unbound,
    cfn<TaskSnapshotArgument,address,address> find) on cpu requires nonzero(find) {
    FactCursor cursor=task_snapshot_cursor(snapshots);
    let current=next_task_snapshot(snapshots,address_of(cursor));
    while(current!=address()) {
        let row=unsafe_position<TaskSnapshotRow>(current);
        usize index=0u64;
        while(index<row.count) {
            let word=task_snapshot_word(row.words,index);
            let operand=unsafe_position<SnapshotOperand>(word);
            if(operand.present!=0 && operand.value.kind==OperandKind::Value) {
                unsafe_position<SnapshotOperand>(word)=bind_task_snapshot_argument(operand,context,preserve_unbound,find);
            }
            index+=1u64;
        }
        current=next_task_snapshot(snapshots,address_of(cursor));
    }
}

extern "C" TaskSnapshotArgument find_task_snapshot_name(address bindings,address source) on cpu {
    let target=find_output_binding(bindings,source);
    if(target==address()) {
        return TaskSnapshotArgument(unsafe_position<IdentityKey>(source),address(),0u64,0,0);
    }
    return TaskSnapshotArgument(unsafe_position<IdentityKey>(target),address(),0u64,1,1);
}

extern "C" void bind_task_snapshot_names(address snapshots,address bindings,TaskSnapshotNames role) on cpu {
    bind_task_snapshot_arguments(snapshots,bindings,u32(role==TaskSnapshotNames::Output),c_function(find_task_snapshot_name));
}

void append_task_word(address context,cfn<usize,address,u8,u64> constant,
    cfn<void,address,usize> append,TaskWord word) on cpu requires nonzero(constant) requires nonzero(append) {
    let reg=word.kind==TaskWordKind::Constant ? constant(context,word.scalar,word.value) : word.value;
    append(context,reg);
}

extern "C" u32 materialize_task_conditions(address snapshots,address context,
    cfn<TaskWord,address,SnapshotOperand> word,cfn<usize,address,u8,u64> constant,
    cfn<void,address,usize> append,cfn<void,address,NameBytes,address> finish) on cpu
    requires nonzero(word) requires nonzero(constant) requires nonzero(append)
    requires nonzero(finish) {
    FactCursor cursor=task_snapshot_cursor(snapshots);
    let current=next_task_snapshot(snapshots,address_of(cursor));
    while(current!=address()) {
        let row=unsafe_position<TaskSnapshotRow>(current);
        usize index=0u64;
        while(index<row.count) {
            let operand=unsafe_position<SnapshotOperand>(task_snapshot_word(row.words,index));
            if(operand.present==0) { return 0; }
            let item=word(context,operand);
            if(item.kind==TaskWordKind::Missing) { return 0; }
            append_task_word(context,constant,append,item);
            index+=1u64;
        }
        finish(context,row.name,row.type);
        current=next_task_snapshot(snapshots,address_of(cursor));
    }
    return 1;
}

extern "C" u32 materialize_task_result(usize count,usize available,address context,
    cfn<TaskWord,address,usize> word,cfn<usize,address,u8,u64> constant,
    cfn<void,address,usize> append) on cpu
    requires nonzero(word) requires nonzero(constant) requires nonzero(append) {
    if(count>available) { return 0; }
    if(count==0u64) { return 1; }
    let stride=size_of<TaskWord>();
    if(count>0xffffffffffffffffu64/stride) { abort_memory(); }
    let words=alloc_bytes(count*stride);
    usize index=0u64;
    while(index<count) {
        let item=word(context,index);
        if(item.kind==TaskWordKind::Missing) {
            free_bytes(words);
            return 0;
        }
        unsafe_position<TaskWord>(unsafe_address(address_bits(words)+index*stride))=item;
        index+=1u64;
    }
    index=0u64;
    while(index<count) {
        let item=unsafe_position<TaskWord>(unsafe_address(address_bits(words)+index*stride));
        append_task_word(context,constant,append,item);
        index+=1u64;
    }
    free_bytes(words);
    return 1;
}

extern "C" void bind_task_written_model(TaskBindingExtent extent,address context,
    cfn<void,address,usize,usize> result,cfn<TaskModelRegisters,address,usize> model,
    cfn<void,address,usize,usize> physical,cfn<void,address,usize> symbolic) on cpu
    requires nonzero(result) requires nonzero(model)
    requires nonzero(physical) requires nonzero(symbolic) {
    usize index=0u64;
    while(index<extent.count) {
        let register=unsafe_position<usize>(unsafe_address(address_bits(extent.result)+index*size_of<usize>()));
        result(context,register,index);
        index+=1u64;
    }
    let shared=extent.output_words<extent.model_words ? extent.output_words : extent.model_words;
    index=0u64;
    while(index<shared) {
        let word=model(context,index);
        physical(context,word.model,word.actual);
        if(word.has_symbolic!=0) {
            symbolic(context,word.actual);
        }
        index+=1u64;
    }
}

address replay_slot(address slots,usize index) on cpu {
    return unsafe_address(address_bits(slots)+index*size_of<ReplaySlot>());
}

usize find_replay_slot(address slots,usize count,usize input) on cpu {
    usize first=0u64;
    usize last=count;
    while(first<last) {
        let middle=first+(last-first)/2u64;
        let candidate=unsafe_position<ReplaySlot>(replay_slot(slots,middle)).input;
        if(candidate==input) { return middle; }
        if(candidate<input) { first=middle+1u64; }
        else { last=middle; }
    }
    return count;
}

usize find_replay_source(address slots,usize count,ReplaySource source) on cpu {
    if(source.kind==ReplaySourceKind::Unknown) { return count; }
    usize found=count;
    usize index=0u64;
    while(index<count) {
        let candidate=unsafe_position<ReplaySlot>(replay_slot(slots,index)).source;
        if(candidate.kind==source.kind&&candidate.input==source.input&&candidate.component==source.component) {
            if(found!=count) { return count; }
            found=index;
        }
        index+=1u64;
    }
    return found;
}

extern "C" void plan_call_replays(address slots, usize slot_count, address guards, usize guard_count,
    address selected, cfn<u32, address, usize, address> word) on cpu
    requires nonzero(word) {
    usize guard_index = 0u64;
    while (guard_index < guard_count) {
        let guard = unsafe_position<ReplayGuard>(
            unsafe_address(address_bits(guards) + guard_index * size_of<ReplayGuard>()));
        usize completion = find_replay_source(slots, slot_count, guard.source);
        usize index = 0u64;
        while (index < guard.count) {
            usize word_input = 0u64;
            if (word(guard.words, index, address_of(word_input)) != 0) {
                let slot = find_replay_slot(slots, slot_count, word_input);
                if (slot != slot_count) {
                    unsafe_position<ReplaySlot>(replay_slot(slots, slot)).read = 1;
                    if (completion == slot_count) { completion = slot; }
                }
            }
            index += 1u64;
        }
        usize input = 0xffffffffffffffffu64;
        if (completion != slot_count) {
            let slot = replay_slot(slots, completion);
            unsafe_position<ReplaySlot>(slot).covered = 1;
            input = unsafe_position<ReplaySlot>(slot).input;
        }
        unsafe_position<usize>(unsafe_address(address_bits(selected) + guard_index * size_of<usize>())) = input;
        guard_index += 1u64;
    }
}

struct DestinationRow { OrderedNode links; DestinationCandidate value; };

extern "C" i32 compare_completion_keys(address left, address right) on cpu {
    let a = unsafe_position<ReplaySource>(left);
    let b = unsafe_position<ReplaySource>(right);
    if (a.kind != b.kind) { return u32(a.kind) < u32(b.kind) ? i32(-1) : i32(1); }
    if (a.input != b.input) { return a.input < b.input ? i32(-1) : i32(1); }
    if (a.component != b.component) { return a.component < b.component ? i32(-1) : i32(1); }
    return i32(0);
}

extern "C" u32 choose_task_completion(address candidates, usize count, usize task,
    address out_words, NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) {
    OrderedTree destinations = OrderedTree(address(), 0u64, 0u64, 0u64);
    let tree = address_of(destinations);
    let stride = size_of<DestinationRow>();
    usize index = 0u64;
    while (index < count) {
        let candidate = unsafe_position<DestinationCandidate>(
            unsafe_address(address_bits(candidates) + index * size_of<DestinationCandidate>()));
        if (candidate.ready == 0) {
            fact_tree_clear(tree);
            return 0;
        }
        let found = ordered_tree_seek(tree, stride, address_of(candidate.source), c_function(compare_completion_keys));
        let row = found.entry == address()
            ? ordered_tree_insert_slot(tree, stride, found.parent, found.order) : found.entry;
        unsafe_position<DestinationCandidate>(row) = candidate;
        index += 1u64;
    }
    if (destinations.count == 0u64) { return 0; }

    FactCursor cursor = ordered_tree_cursor(tree, stride);
    let last = unsafe_position<DestinationCandidate>(ordered_tree_step(tree, stride, address_of(cursor), 1));
    if (destinations.count == 1u64) {
        fact_tree_clear(tree);
        array<usize, 2> pair;
        pair[0] = last.low;
        pair[1] = last.high;
        unsafe_position<array<usize, 2>>(out_words) = pair;
        return 1;
    }
    if (last.source.kind != ReplaySourceKind::Input) {
        fact_tree_clear(tree);
        return 0;
    }

    usize low = last.low;
    usize high = last.high;
    let row = ordered_tree_step(tree, stride, address_of(cursor), 0);
    while (row != address()) {
        let candidate = unsafe_position<DestinationCandidate>(row);
        let condition = emit_comparison(code, u8(u32(ComparisonKind::Equal)), task, candidate.source.input);
        low = emit_select_word(code, condition, candidate.low, low);
        high = emit_select_word(code, condition, candidate.high, high);
        row = ordered_tree_step(tree, stride, address_of(cursor), 0);
    }
    fact_tree_clear(tree);
    array<usize, 2> pair;
    pair[0] = low;
    pair[1] = high;
    unsafe_position<array<usize, 2>>(out_words) = pair;
    return 2;
}

