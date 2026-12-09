module bootstrap.proof_origins;
import bootstrap.ordered_tree;
import bootstrap.fact_key;

extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

address origin_at(address records,usize index) on cpu {
    return unsafe_address(address_bits(records)+index*size_of<IdentityKey>());
}

address origin_list_entry(address list,usize index) on cpu {
    return origin_at(unsafe_position<OrderedTree>(list).records,index);
}

extern "C" OriginStorageView origin_storage_view(address owner) on cpu {
    let tree=unsafe_position<OrderedTree>(owner);
    return OriginStorageView(tree.records,tree.count);
}

extern "C" address origin_list_get(address list,usize index) on cpu {
    if(index>=unsafe_position<OrderedTree>(list).count){return address();}
    return origin_list_entry(list,index);
}

extern "C" i32 origin_list_compare(address left,address right) on cpu {
    let a=unsafe_position<OrderedTree>(left);
    let b=unsafe_position<OrderedTree>(right);
    let count=min(a.count,b.count);
    usize index=0u64;
    while(index<count){
        let order=order_identity(origin_at(a.records,index),origin_at(b.records,index));
        if(order!=i32(0)){return order;}
        index+=1u64;
    }
    if(a.count==b.count){return i32(0);}
    return a.count<b.count ? -i32(1) : i32(1);
}

usize origin_list_index(OrderedTree row,address identity) on cpu {
    usize index=0u64;
    while(index<row.count){
        if(order_identity(origin_at(row.records,index),identity)==0){return index;}
        index+=1u64;
    }
    return row.count;
}

bool origin_list_contains(address list,address identity) on cpu {
    OrderedTree row=unsafe_position<OrderedTree>(list);
    return origin_list_index(row,identity)!=row.count;
}

extern "C" void origin_list_insert(address list,usize index,address identity) on cpu {
    ordered_tree_prepare(list,size_of<IdentityKey>());
    OrderedTree current=unsafe_position<OrderedTree>(list);
    if(index<current.count){
        RtlMoveMemory(origin_at(current.records,index+1u64),origin_at(current.records,index),
            (current.count-index)*size_of<IdentityKey>());
    }
    RtlMoveMemory(origin_at(current.records,index),identity,size_of<IdentityKey>());
    unsafe_position<OrderedTree>(list).count+=1u64;
}

extern "C" void origin_list_append(address list,address records,usize count) on cpu {
    usize index=0u64;
    while(index<count){
        origin_list_insert(list,unsafe_position<OrderedTree>(list).count,origin_at(records,index));
        index+=1u64;
    }
}

extern "C" void origin_list_copy(address original,address output) on cpu {
    ordered_tree_copy(original,output,size_of<IdentityKey>());
}

extern "C" void origin_list_truncate(address list,usize length) on cpu {
    unsafe_position<OrderedTree>(list).count=min(length,unsafe_position<OrderedTree>(list).count);
}

address origin_row(address rows,usize index) on cpu {
    return unsafe_address(address_bits(unsafe_position<OrderedTree>(rows).records)+index*size_of<OrderedTree>());
}

extern "C" bool origin_rows_equal(address left,address right) on cpu {
    let count=unsafe_position<OrderedTree>(left).count;
    if(count!=unsafe_position<OrderedTree>(right).count){return false;}
    usize index=0u64;
    while(index<count){
        if(origin_list_compare(origin_row(left,index),origin_row(right,index))!=i32(0)){return false;}
        index+=1u64;
    }
    return true;
}

void append_origin_row(address rows,OrderedTree list) on cpu {
    address next=ordered_tree_prepare(rows,size_of<OrderedTree>());
    unsafe_position<OrderedTree>(next)=list;
    unsafe_position<OrderedTree>(rows).count+=1u64;
}

extern "C" void origin_rows_push(address rows,address list) on cpu {
    append_origin_row(rows,unsafe_position<OrderedTree>(list));
    unsafe_position<OrderedTree>(list)=OrderedTree(address(),0u64,0u64,0u64);
}

extern "C" void origin_rows_resize(address rows,usize length) on cpu {
    while(unsafe_position<OrderedTree>(rows).count>length){
        unsafe_position<OrderedTree>(rows).count-=1u64;
        fact_tree_clear(origin_row(rows,unsafe_position<OrderedTree>(rows).count));
    }
    while(unsafe_position<OrderedTree>(rows).count<length){
        append_origin_row(rows,OrderedTree(address(),0u64,0u64,0u64));
    }
}

extern "C" void origin_list_keep_common(address list,address other) on cpu {
    OrderedTree input=unsafe_position<OrderedTree>(list);
    OrderedTree shared=unsafe_position<OrderedTree>(other);
    usize write=0u64;
    usize read=0u64;
    while(read<input.count){
        address source=origin_at(input.records,read);
        if(origin_list_index(shared,source)!=shared.count){
            if(write!=read){RtlMoveMemory(origin_at(input.records,write),source,size_of<IdentityKey>());}
            write+=1u64;
        }
        read+=1u64;
    }
    unsafe_position<OrderedTree>(list).count=write;
}

extern "C" void origin_list_promote(address list,address identity) on cpu {
    OrderedTree row=unsafe_position<OrderedTree>(list);
    usize first=origin_list_index(row,identity);
    if(first==row.count){
        origin_list_insert(list,0u64,identity);
        return;
    }
    if(first!=0u64){
        RtlMoveMemory(origin_at(row.records,1u64),row.records,first*size_of<IdentityKey>());
    }
    RtlMoveMemory(row.records,identity,size_of<IdentityKey>());
    usize read=first+1u64;
    usize write=read;
    while(read<row.count){
        address source=origin_at(row.records,read);
        if(order_identity(source,identity)!=0){
            if(write!=read){RtlMoveMemory(origin_at(row.records,write),source,size_of<IdentityKey>());}
            write+=1u64;
        }
        read+=1u64;
    }
    unsafe_position<OrderedTree>(list).count=write;
}

extern "C" void origin_rows_bind_registers(address rows,address registers,usize width,usize register_count,
                                            RegisterOriginOrder order) on cpu {
    origin_rows_resize(rows,width);
    usize count=min(width,register_count);
    usize component=0u64;
    while(component<count){
        address register=unsafe_address(address_bits(registers)+component*size_of<usize>());
        IdentityKey key=make_key_identity(NumericIdentity(IdentityKind::Register,unsafe_position<usize>(register),0u64,0u64));
        address identity=unsafe_address(address_bits(address_of(key)));
        address slot=origin_row(rows,component);
        if(order==RegisterOriginOrder::Primary){
            origin_list_promote(slot,identity);
        }else if(order==RegisterOriginOrder::Missing
                  ? unsafe_position<OrderedTree>(slot).count==0u64
                  : !origin_list_contains(slot,identity)){
            origin_list_insert(slot,unsafe_position<OrderedTree>(slot).count,identity);
        }
        component+=1u64;
    }
}

extern "C" void origin_rows_copy(address original,address output) on cpu {
    ordered_tree_copy(original,output,size_of<OrderedTree>());
    usize count=unsafe_position<OrderedTree>(original).count;
    usize index=0u64;
    while(index<count){
        address slot=origin_row(output,index);
        unsafe_position<OrderedTree>(slot)=OrderedTree(address(),0u64,0u64,0u64);
        origin_list_copy(origin_row(original,index),slot);
        index+=1u64;
    }
}

extern "C" void origin_rows_replace_field(address output,usize index,address original,usize source) on cpu {
    let row=origin_row(output,index);
    fact_tree_clear(row);
    if(original!=address() && source<unsafe_position<OrderedTree>(original).count){
        origin_list_copy(origin_row(original,source),row);
    }
}

extern "C" void origin_rows_move_field(address output,usize index,address original,usize source) on cpu {
    let target=origin_row(output,index);
    fact_tree_clear(target);
    if(source<unsafe_position<OrderedTree>(original).count){
        let slot=origin_row(original,source);
        unsafe_position<OrderedTree>(target)=unsafe_position<OrderedTree>(slot);
        unsafe_position<OrderedTree>(slot)=OrderedTree(address(),0u64,0u64,0u64);
    }
}

extern "C" void origin_rows_merge_first(address output,address original) on cpu {
    if(unsafe_position<OrderedTree>(output).count==0u64){origin_rows_resize(output,1u64);}
    if(unsafe_position<OrderedTree>(original).count==0u64){return;}
    let target=origin_row(output,0u64);
    let row=unsafe_position<OrderedTree>(origin_row(original,0u64));
    usize at=0u64;
    while(at<row.count){
        let identity=origin_at(row.records,at);
        if(!origin_list_contains(target,identity)){
            origin_list_insert(target,unsafe_position<OrderedTree>(target).count,identity);
        }
        at+=1u64;
    }
}

extern "C" void origin_rows_clear(address rows) on cpu {
    origin_rows_resize(rows,0u64);
    fact_tree_clear(rows);
}

extern "C" void select_proof_addresses(address rows, usize addresses, ProofAddressPriority priority,
        address context, ProofAddressHost host) on cpu
    requires nonzero(host.original) requires nonzero(host.bound) requires nonzero(host.write) {
    usize origins = unsafe_position<OrderedTree>(rows).count;
    usize count = max(origins, addresses);
    usize component = 0u64;
    while (component < count) {
        address chosen = address();
        if (priority == ProofAddressPriority::Original && component < addresses) {
            chosen = host.original(context, component);
        }
        if (chosen != address()) {
            host.write(context, component, chosen, ProofAddressSource::Original);
        } else {
            if (component < origins) {
                OrderedTree row = unsafe_position<OrderedTree>(origin_row(rows, component));
                usize index = row.count;
                while (index != 0u64 && chosen == address()) {
                    index -= 1u64;
                    chosen = host.bound(context, origin_at(row.records, index));
                }
            }
            if (chosen != address()) {
                host.write(context, component, chosen, ProofAddressSource::Bound);
            } else if (priority == ProofAddressPriority::Bound && component < addresses) {
                address source = host.original(context, component);
                if (source != address()) { host.write(context, component, source, ProofAddressSource::Original); }
            }
        }
        component += 1u64;
    }
}
