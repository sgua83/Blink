module bootstrap.stage_fusion_state;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;
import blink.windows.native_rows;

address local_value_at(address values, u64 index) on cpu {
    return unsafe_address(address_bits(values) + index * size_of<LocalValue>());
}

u64 intersect_local_values(address left, u64 left_count,
    address right, u64 right_count) on cpu {
    u64 kept = 0u64;
    u64 a = 0u64;
    u64 b = 0u64;
    while (a < left_count && b < right_count) {
        LocalValue lhs = unsafe_position<LocalValue>(local_value_at(left, a));
        LocalValue rhs = unsafe_position<LocalValue>(local_value_at(right, b));
        if (lhs.slot == rhs.slot && lhs.value == rhs.value) {
            unsafe_position<LocalValue>(local_value_at(left, kept)) = lhs;
            kept += 1u64;
        }
        if (lhs.slot <= rhs.slot) { a += 1u64; }
        if (rhs.slot <= lhs.slot) { b += 1u64; }
    }
    return kept;
}

address span_item_at(Span code,u64 index) on cpu {
    return unsafe_address(address_bits(code.data)+index*u64(code.stride));
}



VfRows vf_empty_rows() on cpu {
    return VfRows(0u64,0u64,0u64);
}

address vf_rows_at(address values,VfRegMap map) on cpu {
    if(map==VfRegMap::Aliases){return address_of(unsafe_position<VfRegisters>(values).aliases);}
    return address_of(unsafe_position<VfRegisters>(values).locals);
}

address vf_row(VfRows rows,u64 index) on cpu {
    return unsafe_address(rows.data+index*size_of<LocalValue>());
}

u64 vf_lower(VfRows rows,u64 slot) on cpu {
    u64 start=0u64;
    u64 end=rows.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        if(unsafe_position<LocalValue>(vf_row(rows,middle)).slot<slot){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

void vf_reserve(inout VfRows rows,u64 needed,u64 stride) on cpu {
    ReadStorage storage=ReadStorage(unsafe_address(rows.data),rows.capacity);
    reserve_reads(storage,needed,stride,0);
    rows.data=address_bits(storage.data);
    rows.capacity=storage.capacity;
}

void vf_release(VfRows rows) on cpu {
    release_reads(ReadStorage(unsafe_address(rows.data),rows.capacity));
}

void vf_move_rows(address target,address source,VfRegMap map) on cpu {
    address dest=vf_rows_at(target,map);
    address origin=vf_rows_at(source,map);
    vf_release(unsafe_position<VfRows>(dest));
    unsafe_position<VfRows>(dest)=unsafe_position<VfRows>(origin);
    unsafe_position<VfRows>(origin)=vf_empty_rows();
}

VfRows vf_copy_rows(VfRows original,usize stride) on cpu {
    VfRows copy=vf_empty_rows();
    if(original.count!=0u64){
        vf_reserve(copy,original.count,stride);
        copy_bytes(unsafe_address(copy.data),unsafe_address(original.data),original.count*stride);
        copy.count=original.count;
    }
    return copy;
}

void vf_release_registers(address values) on cpu {
    VfRegisters registers=unsafe_position<VfRegisters>(values);
    vf_release(registers.aliases);
    vf_release(registers.locals);
}

void vf_merge_aliases(address target,address source) on cpu {
    VfRows left=unsafe_position<VfRegisters>(target).aliases;
    VfRows right=unsafe_position<VfRegisters>(source).aliases;
    if(right.count==0u64){return;}
    u64 size=left.count+right.count;
    vf_reserve(left,size,size_of<LocalValue>());
    u64 a=left.count;
    u64 b=right.count;
    u64 at=size;
    // Retain RHS bindings on duplicate keys, as for the original extend.
    while(b!=0u64){
        LocalValue right_row=unsafe_position<LocalValue>(vf_row(right,b-1u64));
        while(a!=0u64 && unsafe_position<LocalValue>(vf_row(left,a-1u64)).slot>right_row.slot){
            a-=1u64;
            at-=1u64;
            unsafe_position<LocalValue>(vf_row(left,at))=unsafe_position<LocalValue>(vf_row(left,a));
        }
        if(a!=0u64 && unsafe_position<LocalValue>(vf_row(left,a-1u64)).slot==right_row.slot){a-=1u64;}
        b-=1u64;
        at-=1u64;
        unsafe_position<LocalValue>(vf_row(left,at))=right_row;
    }
    u64 size_out=a+size-at;
    while(at<size){
        unsafe_position<LocalValue>(vf_row(left,a))=unsafe_position<LocalValue>(vf_row(left,at));
        a+=1u64;
        at+=1u64;
    }
    left.count=size_out;
    unsafe_position<VfRegisters>(target).aliases=left;
}

VfOptional vf_get(address values,VfRegMap map,u64 slot) on cpu {
    VfRows rows=unsafe_position<VfRows>(vf_rows_at(values,map));
    u64 index=vf_lower(rows,slot);
    if(index<rows.count){
        LocalValue row=unsafe_position<LocalValue>(vf_row(rows,index));
        if(row.slot==slot){return VfOptional(row.value,1);}
    }
    return VfOptional(0u64,0);
}

void vf_put(address values,VfRegMap map,u64 slot,u64 value) on cpu {
    address state=vf_rows_at(values,map);
    VfRows rows=unsafe_position<VfRows>(state);
    u64 index=vf_lower(rows,slot);
    if(index==rows.count || unsafe_position<LocalValue>(vf_row(rows,index)).slot!=slot){
        vf_reserve(rows,rows.count+1u64,size_of<LocalValue>());
        u64 move=rows.count;
        while(move>index){
            unsafe_position<LocalValue>(vf_row(rows,move))=unsafe_position<LocalValue>(vf_row(rows,move-1u64));
            move-=1u64;
        }
        rows.count+=1u64;
        unsafe_position<VfRows>(state)=rows;
    }
    unsafe_position<LocalValue>(vf_row(rows,index))=LocalValue(slot,value);
}

void vf_remove_range(address values,u64 start,u64 end) on cpu {
    VfRows rows=unsafe_position<VfRegisters>(values).locals;
    u64 write=vf_lower(rows,start);
    u64 read=vf_lower(rows,end);
    if(write==read){return;}
    while(read<rows.count){
        unsafe_position<LocalValue>(vf_row(rows,write))=unsafe_position<LocalValue>(vf_row(rows,read));
        write+=1u64;
        read+=1u64;
    }
    unsafe_position<VfRegisters>(values).locals.count=write;
}

extern "C" void vf_remove_local(address values,usize slot) on cpu {
    vf_remove_range(values,slot,slot+1u64);
}

extern "C" u64 vf_value_root(address values,u64 reg) on cpu {
    u64 result=reg;
    VfOptional next=vf_get(values,VfRegMap::Aliases,result);
    while(next.present!=0){result=next.value;next=vf_get(values,VfRegMap::Aliases,result);}
    return result;
}

void vf_rebind_roots(address registers,RewriteSpan roots) on cpu {
    if(unsafe_position<VfRegisters>(registers).aliases.count==0u64){return;}
    u64 index=0u64;
    while(index<roots.count){
        address field=unsafe_address(address_bits(roots.data)+index*roots.stride);
        unsafe_position<usize>(field)=vf_value_root(registers,unsafe_position<usize>(field));
        index+=1u64;
    }
}

VfPath vf_no_path() on cpu { return VfPath(vf_empty_rows(),0); }

VfPath vf_snapshot(address values) on cpu {
    VfRows original=unsafe_position<VfRegisters>(values).locals;
    VfRows rows=vf_empty_rows();
    vf_reserve(rows,original.count,size_of<LocalValue>());
    u64 index=0u64;
    while(index<original.count){
        LocalValue row=unsafe_position<LocalValue>(vf_row(original,index));
        unsafe_position<LocalValue>(vf_row(rows,index))=LocalValue(row.slot,vf_value_root(values,row.value));
        index+=1u64;
    }
    rows.count=original.count;
    return VfPath(rows,1);
}


// A producer borrows its retained instruction slot until this traversal releases the fact.
struct VfMemoryEntry { u64 binding; u64 index; u32 word; u64 value; address producer; };

address vf_registers(address values) on cpu {
    return address_of(unsafe_position<VfValues>(values).registers);
}

address vf_memory_rows(address values) on cpu {
    return address_of(unsafe_position<VfValues>(values).memory);
}

address vf_memory_row(VfRows rows,u64 index) on cpu {
    return unsafe_address(rows.data+index*size_of<VfMemoryEntry>());
}

u64 vf_memory_lower(VfRows rows,u64 binding,u64 index,u32 word) on cpu {
    u64 start=0u64;
    u64 end=rows.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        VfMemoryEntry row=unsafe_position<VfMemoryEntry>(vf_memory_row(rows,middle));
        bool before=row.binding<binding || (row.binding==binding &&
            (row.index<index || (row.index==index && row.word<word)));
        if(before){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

void vf_clear_memory(address values) on cpu {
    unsafe_position<VfRows>(vf_memory_rows(values)).count=0u64;
}

VfMemory vf_memory_get(address values,u64 binding,u64 index,u32 word) on cpu {
    VfRows rows=unsafe_position<VfRows>(vf_memory_rows(values));
    u64 at=vf_memory_lower(rows,binding,index,word);
    if(at<rows.count){
        address element=vf_memory_row(rows,at);
        VfMemoryEntry row=unsafe_position<VfMemoryEntry>(element);
        if(row.binding==binding && row.index==index && row.word==word){
            return VfMemory(row.value,row.producer,1);
        }
    }
    return VfMemory(0u64,address(),0);
}

void vf_memory_insert(address values,u64 binding,u64 index,u32 word,u64 value,address producer) on cpu {
    address state=vf_memory_rows(values);
    VfRows rows=unsafe_position<VfRows>(state);
    u64 at=vf_memory_lower(rows,binding,index,word);
    vf_reserve(rows,rows.count+1u64,size_of<VfMemoryEntry>());
    if(at<rows.count){
        copy_bytes(vf_memory_row(rows,at+1u64),vf_memory_row(rows,at),(rows.count-at)*size_of<VfMemoryEntry>());
    }
    address dst=vf_memory_row(rows,at);
    unsafe_position<VfMemoryEntry>(dst)=VfMemoryEntry(binding,index,word,value,producer);
    rows.count+=1u64;
    unsafe_position<VfRows>(state)=rows;
}

void vf_memory_forget(address values,u64 binding,bool store,u64 index,u32 word) on cpu {
    address state=vf_memory_rows(values);
    VfRows rows=unsafe_position<VfRows>(state);
    u64 read=vf_memory_lower(rows,binding,0u64,0);
    u64 write=read;
    // The contiguous binding range is the only range a write can invalidate.
    while(read<rows.count){
        address old=vf_memory_row(rows,read);
        VfMemoryEntry entry=unsafe_position<VfMemoryEntry>(old);
        if(entry.binding!=binding){break;}
        if(store && entry.index==index && entry.word!=word){
            if(write!=read){copy_bytes(vf_memory_row(rows,write),old,size_of<VfMemoryEntry>());}
            write+=1u64;
        }
        read+=1u64;
    }
    if(write!=read){
        if(read<rows.count){
            copy_bytes(vf_memory_row(rows,write),vf_memory_row(rows,read),(rows.count-read)*size_of<VfMemoryEntry>());
        }
        unsafe_position<VfRows>(state).count=rows.count-(read-write);
    }
}

void vf_forget_alias(View alias,address values,bool memory) on cpu {
    if(alias.tag==ALIAS_LOCAL){vf_remove_range(vf_registers(values),alias.a,alias.a+alias.b);}
    else if(memory){vf_memory_forget(values,alias.a,false,0u64,0);}
}
void vf_forget_indexed(View indexed,address values,bool memory,Host ir) on cpu
    requires nonzero(ir.inspect) {
    if(indexed.tag==INDEXED_DATA && memory){
        vf_memory_forget(values,indexed.a,false,0u64,0);
    }else if(indexed.tag==INDEXED_POINTER){
        usize index=0u64;
        while(index<indexed.second.count){
            View alias=ir.inspect(Node(span_item_at(indexed.second,index),N_MEMORY_ALIAS));
            vf_forget_alias(alias,values,memory);
            index+=1u64;
        }
    }
}
void vf_forget_call(Node source,address values,VfHost host) on cpu
    requires nonzero(host.values.inspect) {
    Host ir=host.values;
    View call=ir.inspect(source);
    usize index=0u64;
    while(index<call.first.count){
        View argument=ir.inspect(Node(span_item_at(call.first,index),N_ARGUMENT));
        if(argument.tag==ARGUMENT_REFERENCE && accessed(argument.a,1)){
            View reference=ir.inspect(argument.left);
            View storage=ir.inspect(reference.left);
            if(storage.tag==STORAGE_INDEXED){
                View indexed=ir.inspect(storage.left);
                if(indexed.tag==INDEXED_POINTER){vf_forget_indexed(indexed,values,true,ir);}
                else{vf_clear_memory(values);}
            }else{
                vf_remove_range(vf_registers(values),storage.a,storage.a+storage.b);
            }
        }
        index+=1u64;
    }
    index=0u64;
    while(index<call.second.count){
        View effect=ir.inspect(Node(span_item_at(call.second,index),N_MEMORY_EFFECT));
        if(accessed(effect.a,1)){vf_forget_alias(ir.inspect(effect.left),values,true);}
        index+=1u64;
    }
}
void vf_merge(inout VfPath left,VfPath right) on cpu {
    if(right.reached!=0){
        if(left.reached==0){left=right;}
        else{
            left.rows.count=intersect_local_values(unsafe_address(left.rows.data),left.rows.count,unsafe_address(right.rows.data),right.rows.count);
            vf_release(right.rows);
        }
    }
}

bool vf_resume(address values,inout VfFlow flow,VfFlow step,bool keep_exits) on cpu {
    if(keep_exits){vf_merge(flow.exits,step.exits);}
    else{vf_release(step.exits.rows);}
    address local=vf_rows_at(vf_registers(values),VfRegMap::Locals);
    bool continuing=step.next.reached!=0;
    vf_release(unsafe_position<VfRows>(local));
    unsafe_position<VfRows>(local)=step.next.rows;
    vf_clear_memory(values);
    return continuing;
}

VfValues vf_empty_values() on cpu {
    return VfValues(VfRegisters(vf_empty_rows(),vf_empty_rows()),vf_empty_rows());
}

VfValues vf_fork_values(address values) on cpu {
    VfRegisters original=unsafe_position<VfRegisters>(vf_registers(values));
    VfRows aliases=vf_copy_rows(original.aliases,size_of<LocalValue>());
    VfRows locals=vf_copy_rows(original.locals,size_of<LocalValue>());
    VfRows memory=vf_copy_rows(unsafe_position<VfRows>(vf_memory_rows(values)),size_of<VfMemoryEntry>());
    return VfValues(VfRegisters(aliases,locals),memory);
}

VfValues vf_take_values(address values) on cpu {
    VfValues child=unsafe_position<VfValues>(values);
    unsafe_position<VfValues>(values)=vf_empty_values();
    return child;
}

void vf_release_values(address values) on cpu {
    vf_release_registers(vf_registers(values));
    vf_release(unsafe_position<VfRows>(vf_memory_rows(values)));
}
