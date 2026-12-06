module bootstrap.entry_contracts;
import bootstrap.bindings;
import bootstrap.native_select;
import bootstrap.ordered_tree;
import codec.value_wire;

struct EntryContract {
    BindingBytes name;
    BindingBytes payload;
};
struct EntryRow {
    OrderedNode links;
    EntryContract contract;
};

BindingBytes empty_bytes() on cpu {
    return BindingBytes(address(),0u64);
}

WireRootBinding wire_error(WireRootStatus status,BindingBytes diagnostic) on cpu {
    return WireRootBinding(RootBinding(SelectRoots(address(),0u64),empty_bytes()),diagnostic,status);
}

extern "C" i32 compare_entry_name(address key,address row) on cpu {
    let name=unsafe_position<BindingBytes>(key);
    return bytes_compare(name,unsafe_position<EntryContract>(row).name);
}

extern "C" BindingBytes lookup_entry_wire(address tree,BindingBytes name) on cpu {
    let place=ordered_tree_seek(tree,size_of<EntryRow>(),address_of(name),c_function(compare_entry_name));
    if(place.entry==address()){return empty_bytes();}
    return unsafe_position<EntryContract>(place.entry).payload;
}

WireRootBinding read_entry_contracts(address names,u64 count,Bytes input,address tree,
    cfn<u32,BindingBytes> valid_text) on cpu requires nonzero(valid_text) {
    u64 position=0u64;
    let entries=fixed_value(input,position,8);
    if(entries.status!=ReadStatus::Success){return wire_error(WireRootStatus::Truncated,empty_bytes());}
    u64 index=0u64;
    while(index<entries.value){
        let key=counted_bytes(input,position);
        if(key.status==ReadStatus::Overflow){return wire_error(WireRootStatus::Overflow,empty_bytes());}
        if(key.status!=ReadStatus::Success){return wire_error(WireRootStatus::Truncated,empty_bytes());}
        let name=BindingBytes(key.value.data,key.value.count);
        if(valid_text(name)==0){return wire_error(WireRootStatus::InvalidName,name);}
        let contract=counted_bytes(input,position);
        if(contract.status!=ReadStatus::Success){return wire_error(WireRootStatus::Truncated,empty_bytes());}
        let place=ordered_tree_seek(tree,size_of<EntryRow>(),address_of(name),c_function(compare_entry_name));
        if(place.entry!=address()){return wire_error(WireRootStatus::Duplicate,name);}
        let row=ordered_tree_insert_slot(tree,size_of<EntryRow>(),place.parent,place.order);
        unsafe_position<EntryContract>(row)=EntryContract(name,BindingBytes(contract.value.data,contract.value.count));
        index+=1u64;
    }
    if(position!=input.count){return wire_error(WireRootStatus::Trailing,empty_bytes());}
    let roots=bind_root_contracts(names,count,tree,c_function(lookup_entry_wire));
    return WireRootBinding(roots,empty_bytes(),WireRootStatus::Ready);
}

extern "C" WireRootBinding bind_wire_root_contracts(address names,u64 count,BindingBytes input,
    cfn<u32,BindingBytes> valid_text) on cpu requires nonzero(valid_text) {
    OrderedTree tree=OrderedTree(address(),0u64,0u64,0u64);
    let bound=read_entry_contracts(names,count,Bytes(input.bytes,input.length),address_of(tree),valid_text);
    fact_tree_clear(address_of(tree));
    return bound;
}
