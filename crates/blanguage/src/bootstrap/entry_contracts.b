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

bool valid_utf8(BindingBytes text) on cpu {
    u64 i = 0u64;
    while (i < text.length) {
        u8 b0 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i));
        if (b0 < u8(128)) {
            i += 1u64;
        } else if (b0 >= u8(194) && b0 <= u8(223)) {
            if (i + 1u64 >= text.length) { return false; }
            u8 b1 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i + 1u64));
            if ((b1 & u8(192)) != u8(128)) { return false; }
            i += 2u64;
        } else if (b0 >= u8(224) && b0 <= u8(239)) {
            if (i + 2u64 >= text.length) { return false; }
            u8 b1 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i + 1u64));
            u8 b2 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i + 2u64));
            if ((b1 & u8(192)) != u8(128) || (b2 & u8(192)) != u8(128)) { return false; }
            if (b0 == u8(224) && b1 < u8(160)) { return false; }
            if (b0 == u8(237) && b1 >= u8(160)) { return false; }
            i += 3u64;
        } else if (b0 >= u8(240) && b0 <= u8(244)) {
            if (i + 3u64 >= text.length) { return false; }
            u8 b1 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i + 1u64));
            u8 b2 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i + 2u64));
            u8 b3 = unsafe_position<u8>(unsafe_address(address_bits(text.bytes) + i + 3u64));
            if ((b1 & u8(192)) != u8(128) || (b2 & u8(192)) != u8(128) || (b3 & u8(192)) != u8(128)) { return false; }
            if (b0 == u8(240) && b1 < u8(144)) { return false; }
            if (b0 == u8(244) && b1 >= u8(144)) { return false; }
            i += 4u64;
        } else {
            return false;
        }
    }
    return true;
}

WireRootBinding read_entry_contracts(address names,u64 count,Bytes input,address tree) on cpu {
    u64 position=0u64;
    let entries=fixed_value(input,position,8);
    if(entries.status!=ReadStatus::Success){return wire_error(WireRootStatus::Truncated,empty_bytes());}
    u64 index=0u64;
    while(index<entries.value){
        let key=counted_bytes(input,position);
        if(key.status==ReadStatus::Overflow){return wire_error(WireRootStatus::Overflow,empty_bytes());}
        if(key.status!=ReadStatus::Success){return wire_error(WireRootStatus::Truncated,empty_bytes());}
        let name=BindingBytes(key.value.data,key.value.count);
        if(!valid_utf8(name)){return wire_error(WireRootStatus::InvalidName,name);}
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

extern "C" WireRootBinding bind_wire_root_contracts(address names,u64 count,BindingBytes input) on cpu {
    OrderedTree tree=OrderedTree(address(),0u64,0u64,0u64);
    let bound=read_entry_contracts(names,count,Bytes(input.bytes,input.length),address_of(tree));
    fact_tree_clear(address_of(tree));
    return bound;
}
