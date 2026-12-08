module bootstrap.ordered_tree;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

address offset(address base, u64 bytes) on cpu {
    return unsafe_address(address_bits(base) + bytes);
}

// The owning tree and row stride are fixed for the whole rotation.
struct TreeRows { address owner; address records; u64 stride; };

address ordered_tree_row(address records,u64 stride,u64 index) on cpu {
    return offset(records,(index-1u64)*stride);
}

u64 height(TreeRows tree,u64 index) on cpu {
    if(index==0u64){return 0u64;}
    return unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,index)).height;
}

void update_height(TreeRows tree,u64 index) on cpu {
    address slot=ordered_tree_row(tree.records,tree.stride,index);
    OrderedNode value=unsafe_position<OrderedNode>(slot);
    unsafe_position<OrderedNode>(slot).height=1u64+max(height(tree,value.left),height(tree,value.right));
}

void set_parent(TreeRows tree,u64 index,u64 parent) on cpu {
    if(index!=0u64){unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,index)).parent=parent;}
}

void replace_child(TreeRows tree,u64 parent,u64 old,u64 fresh) on cpu {
    if(parent==0u64){
        unsafe_position<OrderedTree>(tree.owner).root=fresh;
    }else{
        address slot=ordered_tree_row(tree.records,tree.stride,parent);
        if(unsafe_position<OrderedNode>(slot).left==old){unsafe_position<OrderedNode>(slot).left=fresh;}
        else{unsafe_position<OrderedNode>(slot).right=fresh;}
    }
    set_parent(tree,fresh,parent);
}

u64 rotate(TreeRows tree,u64 low,bool left) on cpu {
    address low_slot=ordered_tree_row(tree.records,tree.stride,low);
    OrderedNode old=unsafe_position<OrderedNode>(low_slot);
    u64 high=left?old.right:old.left;
    address high_slot=ordered_tree_row(tree.records,tree.stride,high);
    OrderedNode elevated=unsafe_position<OrderedNode>(high_slot);
    u64 middle=left?elevated.left:elevated.right;
    replace_child(tree,old.parent,low,high);
    u64 low_outer=left?old.left:old.right;
    u64 high_outer=left?elevated.right:elevated.left;
    if(left){
        unsafe_position<OrderedNode>(low_slot).right=middle;
        unsafe_position<OrderedNode>(high_slot).left=low;
    }else{
        unsafe_position<OrderedNode>(low_slot).left=middle;
        unsafe_position<OrderedNode>(high_slot).right=low;
    }
    set_parent(tree,middle,low);
    unsafe_position<OrderedNode>(low_slot).parent=high;
    u64 low_h=1u64+max(height(tree,low_outer),height(tree,middle));
    unsafe_position<OrderedNode>(low_slot).height=low_h;
    unsafe_position<OrderedNode>(high_slot).height=1u64+max(low_h,height(tree,high_outer));
    return high;
}

void rebalance(TreeRows tree,u64 start) on cpu {
    u64 current=start;
    while(current!=0u64){
        address slot=ordered_tree_row(tree.records,tree.stride,current);
        OrderedNode value=unsafe_position<OrderedNode>(slot);
        u64 left=height(tree,value.left);
        u64 right=height(tree,value.right);
        u64 top=current;
        if(left>right+1u64){
            OrderedNode child=unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,value.left));
            if(height(tree,child.right)>height(tree,child.left)){rotate(tree,value.left,true);}
            top=rotate(tree,current,false);
        }else if(right>left+1u64){
            OrderedNode child=unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,value.right));
            if(height(tree,child.left)>height(tree,child.right)){rotate(tree,value.right,false);}
            top=rotate(tree,current,true);
        }else{
            u64 updated=1u64+max(left,right);
            if(updated==value.height){return;}
            unsafe_position<OrderedNode>(slot).height=updated;
            current=value.parent;
            continue;
        }
        if(height(tree,top)==value.height){return;}
        current=value.parent;
    }
}

u64 ordered_tree_extremum(address records,u64 stride,u64 start,bool reverse) on cpu {
    u64 current=start;
    while(current!=0u64){
        let row=ordered_tree_row(records,stride,current);
        let next=reverse ? unsafe_position<OrderedNode>(row).right : unsafe_position<OrderedNode>(row).left;
        if(next==0u64){break;}
        current=next;
    }
    return current;
}

u64 ordered_tree_neighbor(address records,u64 stride,u64 start,bool reverse) on cpu {
    let first=ordered_tree_row(records,stride,start);
    let next=reverse ? unsafe_position<OrderedNode>(first).left : unsafe_position<OrderedNode>(first).right;
    if(next!=0u64){return ordered_tree_extremum(records,stride,next,reverse);}
    u64 child=start;
    u64 parent=unsafe_position<OrderedNode>(first).parent;
    while(parent!=0u64){
        let row=ordered_tree_row(records,stride,parent);
        let branch=reverse ? unsafe_position<OrderedNode>(row).right : unsafe_position<OrderedNode>(row).left;
        if(branch==child){break;}
        child=parent;
        parent=unsafe_position<OrderedNode>(row).parent;
    }
    return parent;
}

u64 ordered_tree_first(OrderedTree tree,u64 stride) on cpu {
    return ordered_tree_extremum(tree.records,stride,tree.root,false);
}

u64 ordered_tree_next(OrderedTree tree,u64 stride,u64 current) on cpu {
    return ordered_tree_neighbor(tree.records,stride,current,false);
}

address allocate_tree_rows(u64 bytes) on cpu {
    let records = HeapAlloc(GetProcessHeap(),0,bytes);
    if (records == address()) { abort(); }
    return records;
}

void ordered_tree_resize(address owner,OrderedTree tree,u64 stride,u64 capacity) on cpu {
    let records = allocate_tree_rows(capacity * stride);
    if (tree.records != address()) {
        // Copy only live rows, outside the process heap lock.
        RtlMoveMemory(records,tree.records,tree.count * stride);
        HeapFree(GetProcessHeap(),0,tree.records);
    }
    unsafe_position<OrderedTree>(owner).records = records;
    unsafe_position<OrderedTree>(owner).capacity = capacity;
}

void ordered_tree_grow(address owner, OrderedTree tree, u64 bytes, u64 required) on cpu requires nonzero(bytes) {
    let limit = 9223372036854775807u64 / bytes;
    if (required > limit) { abort(); return; }
    let capacity = tree.capacity == 0u64 ? 4u64 : tree.capacity + min(tree.capacity,limit - tree.capacity);
    ordered_tree_resize(owner,tree,bytes,max(required,capacity));
}

extern "C" void fact_tree_clear(address owner) on cpu {
    address records = unsafe_position<OrderedTree>(owner).records;
    if (records != address()) { HeapFree(GetProcessHeap(),0,records); }
    unsafe_position<OrderedTree>(owner) = OrderedTree(address(),0u64,0u64,0u64);
}

void ordered_tree_reset(address owner) on cpu {
    unsafe_position<OrderedTree>(owner).root = 0u64;
    unsafe_position<OrderedTree>(owner).count = 0u64;
}

OrderedTree clone_storage(OrderedTree tree,u64 stride) on cpu {
    let records = allocate_tree_rows(tree.count * stride);
    return OrderedTree(records,tree.root,tree.count,tree.count);
}

void ordered_tree_copy(address original,address output,u64 stride) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(original);
    if (tree.count == 0u64) { return; }
    OrderedTree copy = clone_storage(tree,stride);
    RtlMoveMemory(copy.records,tree.records,tree.count * stride);
    unsafe_position<OrderedTree>(output) = copy;
}

address ordered_tree_prepare(address owner,u64 stride) on cpu requires nonzero(stride) {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    if(tree.count==tree.capacity){
        ordered_tree_grow(owner,tree,stride,tree.count+1u64);
        tree=unsafe_position<OrderedTree>(owner);
    }
    return ordered_tree_row(tree.records,stride,tree.count+1u64);
}

void ordered_tree_publish(address owner,u64 stride,u64 parent,i32 order) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    u64 fresh=tree.count+1u64;
    unsafe_position<OrderedNode>(ordered_tree_row(tree.records,stride,fresh))=OrderedNode(0u64,0u64,parent,1u64);
    if(parent==0u64){
        unsafe_position<OrderedTree>(owner).root=fresh;
    }else{
        address slot=ordered_tree_row(tree.records,stride,parent);
        OrderedNode pnode=unsafe_position<OrderedNode>(slot);
        u64 sibling=0u64;
        if(order<0){
            unsafe_position<OrderedNode>(slot).left=fresh;
            sibling=pnode.right;
        }else{
            unsafe_position<OrderedNode>(slot).right=fresh;
            sibling=pnode.left;
        }
        if(sibling==0u64){
            unsafe_position<OrderedNode>(slot).height=2u64;
            if(pnode.parent!=0u64){
                rebalance(TreeRows(owner,tree.records,stride),pnode.parent);
            }
        }
    }
    unsafe_position<OrderedTree>(owner).count=fresh;
}

// Erase the current key and return its successor's new index for retain.
// Keeping live nodes packed avoids a separate free list and copies only the
// live allocation when a query first needs to own borrowed facts.
u64 ordered_tree_erase_index(address owner,u64 stride,u64 erased) on cpu {
    let stored=unsafe_position<OrderedTree>(owner);
    let tree=TreeRows(owner,stored.records,stride);
    let count=stored.count;
    u64 current = erased;
    u64 next = ordered_tree_neighbor(tree.records,tree.stride,current,false);
    OrderedNode value = unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,current));
    if (value.left != 0u64 && value.right != 0u64) {
        RtlMoveMemory(offset(ordered_tree_row(tree.records,tree.stride,current),size_of<OrderedNode>()),
            offset(ordered_tree_row(tree.records,tree.stride,next),size_of<OrderedNode>()),tree.stride-size_of<OrderedNode>());
        u64 successor = next;
        next = current;
        current = successor;
        value = unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,current));
    }
    u64 child = value.left == 0u64 ? value.right : value.left;
    replace_child(tree,value.parent,current,child);
    rebalance(tree,value.parent);
    if (current != count) {
        OrderedNode moved = unsafe_position<OrderedNode>(ordered_tree_row(tree.records,tree.stride,count));
        RtlMoveMemory(ordered_tree_row(tree.records,tree.stride,current),ordered_tree_row(tree.records,tree.stride,count),tree.stride);
        replace_child(tree,moved.parent,count,current);
        set_parent(tree,moved.left,current);
        set_parent(tree,moved.right,current);
        if (next == count) { next = current; }
    }
    unsafe_position<OrderedTree>(tree.owner).count = count - 1u64;
    return next;
}

OrderedPlace find_ordered_place(address records,u64 stride,address key,
    u64 start,u64 parent,i32 side,cfn<i32,address,address> compare) on cpu requires nonzero(compare) {
    u64 last_parent = parent;
    i32 order = side;
    u64 current = start;
    while (current != 0u64) {
        let cell = ordered_tree_row(records,stride,current);
        let entry = offset(cell,size_of<OrderedNode>());
        order = compare(key,entry);
        if (order == 0) {
            return OrderedPlace(entry,last_parent,i32(0));
        }
        last_parent = current;
        current = order < 0 ? unsafe_position<OrderedNode>(cell).left : unsafe_position<OrderedNode>(cell).right;
    }
    return OrderedPlace(address(),last_parent,order);
}

u64 tree_entry_index(OrderedTree tree,u64 stride,address entry) on cpu requires nonzero(stride) {
    return (address_bits(entry)-address_bits(tree.records)-size_of<OrderedNode>())/stride+1u64;
}

extern "C" OrderedPlace ordered_tree_seek(address owner,u64 stride,address key,cfn<i32,address,address> compare) on cpu
    requires nonzero(compare) {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    return find_ordered_place(tree.records,stride,key,tree.root,0u64,i32(0),compare);
}

// Each incoming key is greater than the previous key, which the caller has
// already merged. Rotations and growth leave its row index valid.
OrderedPlace ordered_tree_seek_next(address owner,u64 stride,address key,
    inout u64 position,cfn<i32,address,address> compare) on cpu
    requires nonzero(stride) requires nonzero(compare) {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 start = tree.root;
    u64 lower = position;
    i32 side = i32(0);
    if (lower != 0u64) {
        u64 child = lower;
        u64 above = unsafe_position<OrderedNode>(ordered_tree_row(tree.records,stride,child)).parent;
        while (above != 0u64) {
            address cell = ordered_tree_row(tree.records,stride,above);
            if (unsafe_position<OrderedNode>(cell).left == child) {
                address entry = offset(cell,size_of<OrderedNode>());
                i32 order = compare(key,entry);
                if (order < 0) { break; }
                if (order == 0) {
                    position = above;
                    return OrderedPlace(entry,unsafe_position<OrderedNode>(cell).parent,i32(0));
                }
                lower = above;
            }
            child = above;
            above = unsafe_position<OrderedNode>(cell).parent;
        }
        start = unsafe_position<OrderedNode>(ordered_tree_row(tree.records,stride,lower)).right;
        side = i32(1);
    }
    OrderedPlace place = find_ordered_place(tree.records,stride,key,start,lower,side,compare);
    position = place.entry == address() ? tree.count+1u64 : tree_entry_index(tree,stride,place.entry);
    return place;
}

extern "C" address ordered_tree_insert_slot(address owner,u64 stride,u64 parent,i32 order) on cpu
    requires nonzero(stride) {
    let cell = ordered_tree_prepare(owner,stride);
    ordered_tree_publish(owner,stride,parent,order);
    return offset(cell,size_of<OrderedNode>());
}

extern "C" void ordered_tree_erase_slot(address owner,u64 stride,address entry) on cpu
    requires nonzero(stride) {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 index = tree_entry_index(tree,stride,entry);
    ordered_tree_erase_index(owner,stride,index);
}

extern "C" void ordered_tree_retain_owned(address owner,u64 stride,address context,cfn<u32,address,address> retain) on cpu
    requires nonzero(retain) {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 index = ordered_tree_extremum(tree.records,stride,tree.root,false);
    while (index != 0u64) {
        let entry = offset(ordered_tree_row(tree.records,stride,index),size_of<OrderedNode>());
        if (retain(context,entry) == 0) {
            index = ordered_tree_erase_index(owner,stride,index);
            tree.count -= 1u64;
        } else {
            index = ordered_tree_neighbor(tree.records,stride,index,false);
        }
    }
}

extern "C" void ordered_tree_clone_owned(address original,address output,u64 stride,address context,
    cfn<void,address,address,address> clone) on cpu
    requires nonzero(clone) {
    OrderedTree source = unsafe_position<OrderedTree>(original);
    if (source.count == 0u64) { return; }
    OrderedTree destination = clone_storage(source,stride);
    u64 index = 1u64;
    while (index <= source.count) {
        let from = ordered_tree_row(source.records,stride,index);
        let to = ordered_tree_row(destination.records,stride,index);
        unsafe_position<OrderedNode>(to) = unsafe_position<OrderedNode>(from);
        clone(context,offset(from,size_of<OrderedNode>()),offset(to,size_of<OrderedNode>()));
        index += 1u64;
    }
    unsafe_position<OrderedTree>(output) = destination;
}

extern "C" FactCursor ordered_tree_cursor(address owner,u64 stride) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    if(tree.count<2u64){return FactCursor(tree.root,tree.root);}
    return FactCursor(ordered_tree_extremum(tree.records,stride,tree.root,false),ordered_tree_extremum(tree.records,stride,tree.root,true));
}

extern "C" address ordered_tree_step(address owner,u64 stride,address cursor,u32 reverse) on cpu {
    FactCursor state = unsafe_position<FactCursor>(cursor);
    if (state.front == 0u64) { return address(); }
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 at = reverse == 0 ? state.front : state.back;
    if (state.front == state.back) {
        state = FactCursor(0u64,0u64);
    } else if (reverse == 0) {
        state.front = ordered_tree_neighbor(tree.records,stride,state.front,false);
    } else {
        state.back = ordered_tree_neighbor(tree.records,stride,state.back,true);
    }
    unsafe_position<FactCursor>(cursor) = state;
    return offset(ordered_tree_row(tree.records,stride,at),size_of<OrderedNode>());
}


LinkedTree ordered_tree_link_sorted(address records,u64 stride,u64 first,u64 count,u64 parent) on cpu {
    if (count == 0u64) { return LinkedTree(0u64,0u64); }
    let left_count = count / 2u64;
    let index = first + left_count;
    let left = ordered_tree_link_sorted(records,stride,first,left_count,index);
    let right = ordered_tree_link_sorted(records,stride,index + 1u64,count - left_count - 1u64,index);
    let height = 1u64 + max(left.height,right.height);
    unsafe_position<OrderedNode>(ordered_tree_row(records,stride,index)) = OrderedNode(left.root,right.root,parent,height);
    return LinkedTree(index,height);
}

extern "C" i32 ordered_tree_compare(address left,address right,u64 stride,
    cfn<i32,address,address> compare) on cpu requires nonzero(compare) {
    if(left==right){return i32(0);}
    let first_tree=unsafe_position<OrderedTree>(left);
    let second_tree=unsafe_position<OrderedTree>(right);
    if(first_tree.records==second_tree.records && first_tree.root==second_tree.root && first_tree.count==second_tree.count){
        return i32(0);
    }
    let left_count=first_tree.count;
    let right_count=second_tree.count;
    u64 remaining=min(left_count,right_count);
    if(remaining!=0u64){
        let first_rows=first_tree.records;
        let second_rows=second_tree.records;
        u64 first=ordered_tree_extremum(first_rows,stride,first_tree.root,false);
        u64 second=ordered_tree_extremum(second_rows,stride,second_tree.root,false);
        while(true){
            let a=offset(ordered_tree_row(first_rows,stride,first),size_of<OrderedNode>());
            let b=offset(ordered_tree_row(second_rows,stride,second),size_of<OrderedNode>());
            let order=compare(a,b);
            if(order!=i32(0)){return order;}
            remaining-=1u64;
            if(remaining==0u64){break;}
            first=ordered_tree_neighbor(first_rows,stride,first,false);
            second=ordered_tree_neighbor(second_rows,stride,second,false);
        }
    }
    return left_count<right_count ? -i32(1) : i32(left_count>right_count);
}
