module bootstrap.compiled_task_inputs;
import blink.windows.native_rows;
import codec.value_wire;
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

struct TaskSnapshotRecord { OrderedNode node; TaskSnapshotRow row; };

TaskSnapshotRow allocate_task_snapshot(NameBytes name,address type,usize count) on cpu {
    let limit=0xffffffffffffffffu64;
    let stride=size_of<SnapshotOperand>();
    let alignment=align_of<SnapshotOperand>();
    if(name.length>limit-(alignment-1u64)) { abort_memory(); }
    let offset=(name.length+(alignment-1u64))&~(alignment-1u64);
    if(count>(limit-offset)/stride) { abort_memory(); }
    let storage=alloc_bytes(max(1u64,offset+count*stride));
    if(name.length!=0u64) { copy_bytes(storage,name.bytes,name.length); }
    let words=unsafe_address(address_bits(storage)+offset);
    return TaskSnapshotRow(NameBytes(storage,name.length),type,words,count);
}

TaskSnapshotRow copy_task_snapshot(TaskSnapshotRow row,address type) on cpu {
    let output=allocate_task_snapshot(row.name,type,row.count);
    if(row.count!=0u64) { copy_bytes(output.words,row.words,row.count*size_of<SnapshotOperand>()); }
    return output;
}

void drop_task_snapshot(TaskSnapshotRow row,cfn<void,address> drop_type) on cpu requires nonzero(drop_type) {
    drop_type(row.type);
    free_bytes(row.name.bytes);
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

extern "C" void capture_task_snapshots(address snapshots,usize clauses,address context,
    cfn<void,address,usize,address,cfn<void,address,NameBytes>> roots_callback,
    cfn<TaskSnapshotInput,address> next,cfn<SnapshotOperand,address,usize,u32> word,
    cfn<address,address> keep_type,cfn<void,address> drop_type) on cpu
    requires nonzero(roots_callback) requires nonzero(next) requires nonzero(word)
    requires nonzero(keep_type) requires nonzero(drop_type) {
    OrderedTree names=OrderedTree(address(),0u64,0u64,0u64);
    let roots=address_of(names);
    let stride=size_of<TaskSnapshotRoot>();
    usize clause=0u64;
    while(clause<clauses) {
        roots_callback(context,clause,roots,c_function(remember_snapshot_root));
        clause+=1u64;
    }
    while(names.count!=0u64) {
        let input=next(context);
        if(input.key.bytes==address()) { break; }
        let root=task_snapshot_root(input.key);
        let found=ordered_tree_seek(roots,stride,address_of(root),c_function(compare_snapshot_roots));
        if(found.entry!=address()) {
            let row=allocate_task_snapshot(input.key,keep_type(input.type),input.components);
            usize part=0u64;
            while(part<input.components) {
                unsafe_position<SnapshotOperand>(task_snapshot_word(row.words,part))
                    =word(input.value,part,input.literal);
                part+=1u64;
            }
            store_task_snapshot(snapshots,row,drop_type);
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

extern "C" void write_task_snapshots(address snapshots,address output,
    cfn<void,address,address> write_ty,cfn<void,address,address> write_operand,
    cfn<void,address,address,u64> append) on cpu
    requires nonzero(write_ty) requires nonzero(write_operand) requires nonzero(append) {
    let count=unsafe_position<OrderedTree>(snapshots).count;
    wide(count,output,append);
    FactCursor cursor=task_snapshot_cursor(snapshots);
    address row_ptr=next_task_snapshot(snapshots,address_of(cursor));
    while(row_ptr!=address()) {
        let row=unsafe_position<TaskSnapshotRow>(row_ptr);
        wide(row.name.length,output,append);
        if(row.name.length!=0u64) { append(output,row.name.bytes,row.name.length); }
        write_ty(row.type,output);
        wide(row.count,output,append);
        usize part=0u64;
        while(part<row.count) {
            write_operand(task_snapshot_word(row.words,part),output);
            part+=1u64;
        }
        row_ptr=next_task_snapshot(snapshots,address_of(cursor));
    }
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
