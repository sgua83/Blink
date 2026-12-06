module bootstrap.borrow_storage;
import bootstrap.ordered_tree;
import bootstrap.clause_storage;

extern "C" void RtlMoveMemory(address output,address input,u64 bytes) on cpu from "KERNEL32.dll";

struct BorrowEdgeClone { usize condition; cfn<void,address,address> key; };

extern "C" void clone_borrow_edge_payload(address context,address source,address output) on cpu {
    let clone=unsafe_position<BorrowEdgeClone>(context);
    if(clone.key!=cfn<void,address,address>()){clone.key(source,output);}
    else{RtlMoveMemory(output,source,clone.condition);}
    let path=unsafe_position<address>(unsafe_address(address_bits(source)+clone.condition));
    clause_retain(path);
    unsafe_position<address>(unsafe_address(address_bits(output)+clone.condition))=path;
}

extern "C" void clone_borrow_edge_tree(BorrowEdgeGroup source,address output,cfn<void,address,address> key) on cpu {
    let clone=BorrowEdgeClone(source.condition,key);
    ordered_tree_clone_owned(source.tree,output,source.stride,address_of(clone),c_function(clone_borrow_edge_payload));
}

extern "C" void release_borrow_edge_payload(address edge,usize condition,cfn<void,address> key) on cpu {
    if(key!=cfn<void,address>()){key(edge);}
    clause_release(unsafe_position<address>(unsafe_address(address_bits(edge)+condition)));
}

extern "C" address take_borrow_edge(BorrowEdgeGroup group,address edge,cfn<void,address> key) on cpu
    requires nonzero(group.stride) {
    if(edge==address()){return address();}
    let path=unsafe_position<address>(unsafe_address(address_bits(edge)+group.condition));
    if(key!=cfn<void,address>()){key(edge);}
    ordered_tree_erase_slot(group.tree,group.stride,edge);
    return path;
}

extern "C" void release_borrow_edge_tail(BorrowEdgeGroup group,address cursor,cfn<void,address> key) on cpu {
    address edge=ordered_tree_step(group.tree,group.stride,cursor,0);
    while(edge!=address()){
        release_borrow_edge_payload(edge,group.condition,key);
        edge=ordered_tree_step(group.tree,group.stride,cursor,0);
    }
    fact_tree_clear(group.tree);
}

extern "C" void release_borrow_edge_tree(BorrowEdgeGroup group,cfn<void,address> key) on cpu {
    FactCursor cursor=ordered_tree_cursor(group.tree,group.stride);
    release_borrow_edge_tail(group,address_of(cursor),key);
}
