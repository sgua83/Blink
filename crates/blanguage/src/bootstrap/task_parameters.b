module bootstrap.task_parameters;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.output_bindings;
import bootstrap.integer_ranges;
import codec.builtin_type;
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

struct WaitWordCell { OrderedNode node; WaitWord word; };

extern "C" i32 compare_wait_words(address left,address right) on cpu {
    let a=unsafe_position<WaitWord>(left);
    let b=unsafe_position<WaitWord>(right);
    if (a.offset!=b.offset) { return a.offset<b.offset ? i32(-1) : i32(1); }
    return i32(a.scalar)-i32(b.scalar);
}

extern "C" WaitExtent merge_wait_layout(address inputs,address output,WaitExtent original,WaitHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.word) requires nonzero(host.append) {
    WaitExtent extent=original;
    OrderedTree words=OrderedTree(address(),0u64,0u64,0u64);
    let tree=address_of(words);
    let stride=size_of<WaitWordCell>();
    while (true) {
        let input=host.next(inputs);
        if (input.type==address()) { break; }
        extent.size=max(extent.size,input.offset+input.extent.size);
        extent.alignment=max(extent.alignment,input.extent.alignment);
        usize component=0u64;
        while (component<input.components) {
            let relative=host.word(input.type,component);
            let word=WaitWord(input.offset+relative.offset,relative.scalar);
            let found=ordered_tree_seek(tree,stride,address_of(word),c_function(compare_wait_words));
            if (found.entry==address()) {
                let entry=ordered_tree_insert_slot(tree,stride,found.parent,found.order);
                unsafe_position<WaitWord>(entry)=word;
            }
            component+=1u64;
        }
    }
    FactCursor cursor=ordered_tree_cursor(tree,stride);
    address entry=ordered_tree_step(tree,stride,address_of(cursor),0);
    while (entry!=address()) {
        host.append(output,unsafe_position<WaitWord>(entry));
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

extern "C" usize completion_word(CompletionFields fields,WaitWord word,cfn<WaitWord,address,usize> inspect) on cpu
    requires nonzero(inspect) {
    usize index=0u64;
    while(index<fields.count) {
        let current=inspect(fields.type,index);
        if(current.offset==word.offset && current.scalar==word.scalar) { return index; }
        index+=1u64;
    }
    return fields.count;
}

extern "C" usize project_completion_slots(CompletionFields output,address slots,CompletionFields input,
    u32 base,address projected,cfn<WaitWord,address,usize> inspect) on cpu requires nonzero(inspect) {
    usize index=0u64;
    while(index<input.count) {
        let word=inspect(input.type,index);
        let entry=completion_word(output,WaitWord(base+word.offset,word.scalar),inspect);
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

extern "C" void initialize_completion(address slots,u32 status,CompletionHeader header,address context,
    cfn<void,address,usize,u32> store) on cpu requires nonzero(store) {
    store(context,unsafe_position<usize>(component_slot(slots,0u64)),status);
    store(context,unsafe_position<usize>(component_slot(slots,1u64)),header.size);
    store(context,unsafe_position<usize>(component_slot(slots,2u64)),header.payload);
}

extern "C" void read_completion(CompletionFields fields,address slots,address registers,address context,
    CompletionReadHost host) on cpu requires nonzero(host.inspect) requires nonzero(host.local) requires nonzero(host.indexed) {
    usize index=0u64;
    while(index<fields.count) {
        let word=host.inspect(fields.type,index);
        let reg=slots==address()
            ? host.indexed(context,word.scalar,word.offset)
            : host.local(context,word.scalar,unsafe_position<usize>(component_slot(slots,COMPLETION_HEADER_WORDS+index)));
        unsafe_position<usize>(component_slot(registers,index))=reg;
        index+=1u64;
    }
}

extern "C" WaitExtent pack_task_arguments(address context,PacketHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.append) {
    WaitExtent extent=WaitExtent(0,1);
    usize field=0u64;
    usize dataset=0u64;
    while(true) {
        let argument=host.next(context);
        if(argument.kind==PacketArgumentKind::End) { break; }
        if(argument.kind==PacketArgumentKind::Frame) { continue; }
        let alignment=argument.extent.alignment;
        if(alignment==0) { return WaitExtent(0,0); }
        let placement=place(extent.size,extent.alignment,argument.extent.size,alignment);
        if(placement.end>0xffffffffu64) { return WaitExtent(0,0); }
        extent=WaitExtent(u32(placement.end),placement.alignment);
        let mode=argument.kind==PacketArgumentKind::Position && argument.owns_position!=0
            ? PacketFieldMode::OwnedPosition : argument.mode;
        let borrowed=mode==PacketFieldMode::ReadDataset || mode==PacketFieldMode::WriteDataset || mode==PacketFieldMode::InOutDataset;
        let ordinal=borrowed ? dataset : field;
        host.append(context,PacketField(u32(placement.offset),mode,ordinal));
        field+=1u64;
        if(borrowed) { dataset+=1u64; }
    }
    let alignment=extent.alignment;
    if(alignment==0) { return WaitExtent(0,0); }
    let size=natural_size(extent.size,alignment);
    return size>0xffffffffu64 ? WaitExtent(0,0) : WaitExtent(u32(size),extent.alignment);
}

const usize NO_LAUNCH_GUARD=0xffffffffffffffffu64;
struct LaunchGuardRow { usize parameter; usize index; };
struct LaunchGuardCell { OrderedNode node; LaunchGuardRow guard; };

extern "C" i32 compare_launch_guards(address left,address right) on cpu {
    let a=unsafe_position<LaunchGuardRow>(left).parameter;
    let b=unsafe_position<LaunchGuardRow>(right).parameter;
    return a==b ? i32(0) : a<b ? i32(-1) : i32(1);
}

extern "C" void collect_launch_outputs(usize arguments,usize guards,address context,LaunchOutputHost host) on cpu
    requires nonzero(host.argument) requires nonzero(host.guard) requires nonzero(host.append) {
    OrderedTree ranks=OrderedTree(address(),0u64,0u64,0u64);
    let tree=address_of(ranks);
    let stride=size_of<LaunchGuardCell>();
    usize index=0u64;
    while(index<guards) {
        let guard=host.guard(context,index);
        if(guard.applicable!=0) {
            let row=LaunchGuardRow(guard.parameter,index);
            let found=ordered_tree_seek(tree,stride,address_of(row),c_function(compare_launch_guards));
            let data=found.entry==address()
                ? ordered_tree_insert_slot(tree,stride,found.parent,found.order) : found.entry;
            unsafe_position<LaunchGuardRow>(data)=row;
        }
        index+=1u64;
    }
    index=0u64;
    usize field=0u64;
    while(index<arguments) {
        let arg=host.argument(context,index);
        if(arg.kind!=LaunchArgumentKind::Frame) {
            if(arg.writes!=0 && arg.cleanup!=0 && arg.parameter!=NO_LAUNCH_GUARD) {
                usize guard=NO_LAUNCH_GUARD;
                if(arg.kind==LaunchArgumentKind::Position || arg.replaces!=0) {
                    let key=LaunchGuardRow(arg.parameter,0u64);
                    let found=ordered_tree_seek(tree,stride,address_of(key),c_function(compare_launch_guards));
                    if(found.entry!=address()) { guard=unsafe_position<LaunchGuardRow>(found.entry).index; }
                }
                host.append(context,LaunchOutput(index,field,guard));
            }
            field+=1u64;
        }
        index+=1u64;
    }
    fact_tree_clear(tree);
}

extern "C" u64 layout_launch_outputs(LaunchOutputSpace space,usize count,address context,LaunchOutputLayoutHost host) on cpu
    requires nonzero(space.alignment) requires nonzero(host.inspect) requires nonzero(host.append) {
    u32 tail=space.tail;
    usize index=0u64;
    usize marker=0u64;
    while(index<count) {
        let ready=host.inspect(context,index);
        if(ready.present!=0) {
            let begin=natural_size(tail,space.alignment);
            if(begin>0xffffffffu64 || ready.owners>0xffffffffu64) { return 0x100000000u64; }
            let width=u64(space.width)*ready.owners;
            if(width>0xffffffffu64-begin) { return 0x100000000u64; }
            tail=u32(begin+width);
            host.append(context,LaunchOutputPlace(index,marker,u32(begin),1));
            marker+=1u64;
        } else {
            host.append(context,LaunchOutputPlace(index,0u64,0,0));
        }
        index+=1u64;
    }
    return u64(tail);
}

struct TaskSnapshotRoot { OrderedNode node; NameBytes name; };

extern "C" i32 compare_snapshot_roots(address left,address right) on cpu {
    return compare_name(unsafe_position<NameBytes>(left),unsafe_position<NameBytes>(right));
}

extern "C" void remember_snapshot_root(address roots,NameBytes name) on cpu {
    let stride=size_of<TaskSnapshotRoot>();
    let found=ordered_tree_seek(roots,stride,address_of(name),c_function(compare_snapshot_roots));
    if(found.entry==address()) {
        let slot=ordered_tree_insert_slot(roots,stride,found.parent,found.order);
        unsafe_position<NameBytes>(slot)=name;
    }
}

NameBytes task_snapshot_root(NameBytes key) on cpu {
    u64 index=0u64;
    while(index<key.length) {
        let byte=unsafe_position<u8>(unsafe_address(address_bits(key.bytes)+index));
        if(byte==46) { break; }
        index+=1u64;
    }
    return NameBytes(key.bytes,index);
}

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address records) on cpu from "KERNEL32.dll";
extern "C" address memcpy(address target,address source,usize size) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct TaskSnapshotRecord { OrderedNode node; TaskSnapshotRow row; };

TaskSnapshotRow allocate_task_snapshot(NameBytes name,address type,usize count) on cpu {
    let limit=0xffffffffffffffffu64;
    let stride=size_of<SnapshotOperand>();
    let alignment=align_of<SnapshotOperand>();
    if(name.length>limit-(alignment-1u64)) { abort(); }
    let offset=(name.length+(alignment-1u64))&~(alignment-1u64);
    if(count>(limit-offset)/stride) { abort(); }
    let storage=HeapAlloc(GetProcessHeap(),0,max(1u64,offset+count*stride));
    if(storage==address()) { abort(); }
    if(name.length!=0u64) { memcpy(storage,name.bytes,name.length); }
    let words=unsafe_address(address_bits(storage)+offset);
    return TaskSnapshotRow(NameBytes(storage,name.length),type,words,count);
}

TaskSnapshotRow copy_task_snapshot(TaskSnapshotRow row,address type) on cpu {
    let output=allocate_task_snapshot(row.name,type,row.count);
    if(row.count!=0u64) { memcpy(output.words,row.words,row.count*size_of<SnapshotOperand>()); }
    return output;
}

void drop_task_snapshot(TaskSnapshotRow row,cfn<void,address> drop_type) on cpu requires nonzero(drop_type) {
    drop_type(row.type);
    HeapFree(GetProcessHeap(),0,row.name.bytes);
}

void store_task_snapshot(address snapshots,TaskSnapshotRow row,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type) {
    let stride=size_of<TaskSnapshotRecord>();
    let place=ordered_tree_seek(snapshots,stride,address_of(row.name),c_function(compare_snapshot_roots));
    address destination=place.entry;
    if(destination==address()) {
        destination=ordered_tree_insert_slot(snapshots,stride,place.parent,place.order);
    } else {
        drop_task_snapshot(unsafe_position<TaskSnapshotRow>(destination),drop_type);
    }
    unsafe_position<TaskSnapshotRow>(destination)=row;
}

address task_snapshot_word(address row,usize index) on cpu {
    return unsafe_address(address_bits(row)+index*size_of<SnapshotOperand>());
}

extern "C" void capture_task_snapshots(address snapshots,usize clauses,address context,TaskSnapshotHost host) on cpu
    requires nonzero(host.roots) requires nonzero(host.next) requires nonzero(host.word)
    requires nonzero(host.keep_type) requires nonzero(host.drop_type) {
    OrderedTree names=OrderedTree(address(),0u64,0u64,0u64);
    let roots=address_of(names);
    let stride=size_of<TaskSnapshotRoot>();
    usize clause=0u64;
    while(clause<clauses) {
        host.roots(context,clause,roots,c_function(remember_snapshot_root));
        clause+=1u64;
    }
    while(names.count!=0u64) {
        let input=host.next(context);
        if(input.key.bytes==address()) { break; }
        let root=task_snapshot_root(input.key);
        let found=ordered_tree_seek(roots,stride,address_of(root),c_function(compare_snapshot_roots));
        if(found.entry!=address()) {
            let row=allocate_task_snapshot(input.key,host.keep_type(input.type),input.components);
            usize part=0u64;
            while(part<input.components) {
                unsafe_position<SnapshotOperand>(task_snapshot_word(row.words,part))
                    =host.word(input.value,part,input.literal);
                part+=1u64;
            }
            store_task_snapshot(snapshots,row,host.drop_type);
        }
    }
    fact_tree_clear(roots);
}

extern "C" void insert_task_snapshot(address snapshots,TaskSnapshotRow row,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type) {
    store_task_snapshot(snapshots,copy_task_snapshot(row,row.type),drop_type);
}

extern "C" FactCursor task_snapshot_cursor(address snapshots) on cpu {
    return ordered_tree_cursor(snapshots,size_of<TaskSnapshotRecord>());
}

extern "C" address next_task_snapshot(address snapshots,address cursor) on cpu {
    return ordered_tree_step(snapshots,size_of<TaskSnapshotRecord>(),cursor,0);
}

extern "C" void clone_task_snapshots(address snapshots,address copy,cfn<address,address> retain_type) on cpu
    requires nonzero(retain_type) {
    ordered_tree_copy(snapshots,copy,size_of<TaskSnapshotRecord>());
    FactCursor cursor=task_snapshot_cursor(copy);
    let row=next_task_snapshot(copy,address_of(cursor));
    while(row!=address()) {
        let snapshot=unsafe_position<TaskSnapshotRow>(row);
        unsafe_position<TaskSnapshotRow>(row)=copy_task_snapshot(snapshot,retain_type(snapshot.type));
        row=next_task_snapshot(copy,address_of(cursor));
    }
}

extern "C" void clear_task_snapshots(address snapshots,cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type) {
    FactCursor cursor=task_snapshot_cursor(snapshots);
    let row=next_task_snapshot(snapshots,address_of(cursor));
    while(row!=address()) {
        drop_task_snapshot(unsafe_position<TaskSnapshotRow>(row),drop_type);
        row=next_task_snapshot(snapshots,address_of(cursor));
    }
    fact_tree_clear(snapshots);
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

extern "C" u32 materialize_task_conditions(address snapshots,address context,TaskConditionWords host) on cpu
    requires nonzero(host.word) requires nonzero(host.constant) requires nonzero(host.append)
    requires nonzero(host.finish) {
    FactCursor cursor=task_snapshot_cursor(snapshots);
    let current=next_task_snapshot(snapshots,address_of(cursor));
    while(current!=address()) {
        let row=unsafe_position<TaskSnapshotRow>(current);
        usize index=0u64;
        while(index<row.count) {
            let operand=unsafe_position<SnapshotOperand>(task_snapshot_word(row.words,index));
            if(operand.present==0) { return 0; }
            let word=host.word(context,operand);
            if(word.kind==TaskWordKind::Missing) { return 0; }
            append_task_word(context,host.constant,host.append,word);
            index+=1u64;
        }
        host.finish(context,row.name,row.type);
        current=next_task_snapshot(snapshots,address_of(cursor));
    }
    return 1;
}

extern "C" u32 materialize_task_result(usize count,usize available,address context,TaskWordHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.constant) requires nonzero(host.append) {
    if(count>available) { return 0; }
    if(count==0u64) { return 1; }
    let stride=size_of<TaskWord>();
    if(count>0xffffffffffffffffu64/stride) { abort(); }
    let heap=GetProcessHeap();
    let words=HeapAlloc(heap,0,count*stride);
    if(words==address()) { abort(); }
    usize index=0u64;
    while(index<count) {
        let word=host.word(context,index);
        if(word.kind==TaskWordKind::Missing) {
            HeapFree(heap,0,words);
            return 0;
        }
        unsafe_position<TaskWord>(unsafe_address(address_bits(words)+index*stride))=word;
        index+=1u64;
    }
    index=0u64;
    while(index<count) {
        let word=unsafe_position<TaskWord>(unsafe_address(address_bits(words)+index*stride));
        append_task_word(context,host.constant,host.append,word);
        index+=1u64;
    }
    HeapFree(heap,0,words);
    return 1;
}

extern "C" void bind_task_written_model(TaskBindingExtent extent,address context,TaskBindingHost host) on cpu
    requires nonzero(host.result) requires nonzero(host.model)
    requires nonzero(host.physical) requires nonzero(host.symbolic) {
    usize index=0u64;
    while(index<extent.count) {
        let register=unsafe_position<usize>(unsafe_address(address_bits(extent.result)+index*size_of<usize>()));
        host.result(context,register,index);
        index+=1u64;
    }
    let shared=extent.output_words<extent.model_words ? extent.output_words : extent.model_words;
    index=0u64;
    while(index<shared) {
        let word=host.model(context,index);
        host.physical(context,word.model,word.actual);
        if(word.has_symbolic!=0) {
            host.symbolic(context,word.actual);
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

extern "C" void plan_call_replays(address slots,usize slot_count,address guards,usize guard_count,
    address selected,cfn<ReplayWord,address,usize> word) on cpu requires nonzero(word) {
    usize guard_index=0u64;
    while(guard_index<guard_count) {
        let guard=unsafe_position<ReplayGuard>(unsafe_address(address_bits(guards)+guard_index*size_of<ReplayGuard>()));
        usize completion=find_replay_source(slots,slot_count,guard.source);
        usize index=0u64;
        while(index<guard.count) {
            let result=word(guard.words,index);
            if(result.local!=0) {
                let slot=find_replay_slot(slots,slot_count,result.input);
                if(slot!=slot_count) {
                    unsafe_position<ReplaySlot>(replay_slot(slots,slot)).read=1;
                    if(completion==slot_count) { completion=slot; }
                }
            }
            index+=1u64;
        }
        usize input=0xffffffffffffffffu64;
        if(completion!=slot_count) {
            let slot=replay_slot(slots,completion);
            unsafe_position<ReplaySlot>(slot).covered=1;
            input=unsafe_position<ReplaySlot>(slot).input;
        }
        unsafe_position<usize>(unsafe_address(address_bits(selected)+guard_index*size_of<usize>()))=input;
        guard_index+=1u64;
    }
}

struct DestinationRow { OrderedNode links; DestinationCandidate value; };

extern "C" i32 compare_completion_keys(address left,address right) on cpu {
    let a=unsafe_position<ReplaySource>(left);
    let b=unsafe_position<ReplaySource>(right);
    if(a.kind!=b.kind) { return u32(a.kind)<u32(b.kind) ? i32(-1) : i32(1); }
    if(a.input!=b.input) { return a.input<b.input ? i32(-1) : i32(1); }
    if(a.component!=b.component) { return a.component<b.component ? i32(-1) : i32(1); }
    return i32(0);
}

extern "C" CompletionDestination choose_task_completion(address context,CompletionDestinationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.select) {
    OrderedTree destinations=OrderedTree(address(),0u64,0u64,0u64);
    let tree=address_of(destinations);
    let stride=size_of<DestinationRow>();
    let missing=CompletionDestination(CompletionAddress(0u64,0u64),DestinationKind::Missing);
    while(true) {
        let candidate=host.next(context);
        if(candidate.kind==DestinationCandidateKind::End) { break; }
        if(candidate.kind==DestinationCandidateKind::Unavailable) {
            fact_tree_clear(tree);
            return missing;
        }
        let found=ordered_tree_seek(tree,stride,address_of(candidate.source),c_function(compare_completion_keys));
        let row=found.entry==address()
            ? ordered_tree_insert_slot(tree,stride,found.parent,found.order) : found.entry;
        unsafe_position<DestinationCandidate>(row)=candidate;
    }
    if(destinations.count==0u64) { return missing; }

    FactCursor cursor=ordered_tree_cursor(tree,stride);
    let last=unsafe_position<DestinationCandidate>(ordered_tree_step(tree,stride,address_of(cursor),1));
    if(destinations.count==1u64) {
        fact_tree_clear(tree);
        return CompletionDestination(last.location,DestinationKind::Single);
    }
    if(last.source.kind!=ReplaySourceKind::Input) {
        fact_tree_clear(tree);
        return missing;
    }

    CompletionAddress result=last.location;
    let row=ordered_tree_step(tree,stride,address_of(cursor),0);
    while(row!=address()) {
        let candidate=unsafe_position<DestinationCandidate>(row);
        result=host.select(context,candidate.source.input,candidate.location,result);
        row=ordered_tree_step(tree,stride,address_of(cursor),0);
    }
    fact_tree_clear(tree);
    return CompletionDestination(result,DestinationKind::Selected);
}
