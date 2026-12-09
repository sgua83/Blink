module bootstrap.compiled_task_inputs;
import bootstrap.names;
import bootstrap.ordered_tree;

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

extern "C" usize worker_parameter_start(u32 frame, NameBytes first) on cpu {
    array<u8,13> marker = "__blink_frame";
    if (frame == 0 && compare_name(first, NameBytes(address_of(marker), size_of<array<u8,13>>())) == 0) {
        return 1u64;
    }
    return 0u64;
}
