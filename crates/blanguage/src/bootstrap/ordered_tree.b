module bootstrap.ordered_tree;
import blink.windows.native_rows;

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
    u64 base=address_bits(tree.records);
    u64 stride=tree.stride;
    address low_slot=unsafe_address(base+(low-1u64)*stride);
    OrderedNode old=unsafe_position<OrderedNode>(low_slot);
    u64 high=left?old.right:old.left;
    address high_slot=unsafe_address(base+(high-1u64)*stride);
    OrderedNode elevated=unsafe_position<OrderedNode>(high_slot);
    u64 middle=left?elevated.left:elevated.right;
    if(old.parent==0u64){
        unsafe_position<OrderedTree>(tree.owner).root=high;
    }else{
        address pslot=unsafe_address(base+(old.parent-1u64)*stride);
        if(unsafe_position<OrderedNode>(pslot).left==low){unsafe_position<OrderedNode>(pslot).left=high;}
        else{unsafe_position<OrderedNode>(pslot).right=high;}
    }
    unsafe_position<OrderedNode>(high_slot).parent=old.parent;
    u64 low_outer=left?old.left:old.right;
    u64 high_outer=left?elevated.right:elevated.left;
    if(left){
        unsafe_position<OrderedNode>(low_slot).right=middle;
        unsafe_position<OrderedNode>(high_slot).left=low;
    }else{
        unsafe_position<OrderedNode>(low_slot).left=middle;
        unsafe_position<OrderedNode>(high_slot).right=low;
    }
    if(middle!=0u64){unsafe_position<OrderedNode>(unsafe_address(base+(middle-1u64)*stride)).parent=low;}
    unsafe_position<OrderedNode>(low_slot).parent=high;
    u64 lo_h=low_outer==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(low_outer-1u64)*stride)).height;
    u64 mid_h=middle==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(middle-1u64)*stride)).height;
    u64 low_h=1u64+max(lo_h,mid_h);
    unsafe_position<OrderedNode>(low_slot).height=low_h;
    u64 hi_h=high_outer==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(high_outer-1u64)*stride)).height;
    unsafe_position<OrderedNode>(high_slot).height=1u64+max(low_h,hi_h);
    return high;
}

void rebalance(TreeRows tree,u64 start) on cpu {
    u64 base=address_bits(tree.records);
    u64 stride=tree.stride;
    u64 current=start;
    while(current!=0u64){
        address slot=unsafe_address(base+(current-1u64)*stride);
        OrderedNode value=unsafe_position<OrderedNode>(slot);
        u64 left=value.left==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(value.left-1u64)*stride)).height;
        u64 right=value.right==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(value.right-1u64)*stride)).height;
        u64 top=current;
        if(left>right+1u64){
            OrderedNode child=unsafe_position<OrderedNode>(unsafe_address(base+(value.left-1u64)*stride));
            u64 cl=child.left==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(child.left-1u64)*stride)).height;
            u64 cr=child.right==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(child.right-1u64)*stride)).height;
            if(cr>cl){rotate(tree,value.left,true);}
            top=rotate(tree,current,false);
        }else if(right>left+1u64){
            OrderedNode child=unsafe_position<OrderedNode>(unsafe_address(base+(value.right-1u64)*stride));
            u64 cl=child.left==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(child.left-1u64)*stride)).height;
            u64 cr=child.right==0u64 ? 0u64 : unsafe_position<OrderedNode>(unsafe_address(base+(child.right-1u64)*stride)).height;
            if(cl>cr){rotate(tree,value.right,false);}
            top=rotate(tree,current,true);
        }else{
            u64 updated=1u64+max(left,right);
            if(updated==value.height){return;}
            unsafe_position<OrderedNode>(slot).height=updated;
            current=value.parent;
            continue;
        }
        u64 top_h=unsafe_position<OrderedNode>(unsafe_address(base+(top-1u64)*stride)).height;
        if(top_h==value.height){return;}
        current=value.parent;
    }
}

u64 ordered_tree_extremum(address records,u64 stride,u64 start,bool reverse) on cpu {
    u64 current=start;
    if(current==0u64){return 0u64;}
    u64 base=address_bits(records);
    if(reverse){
        while(true){
            u64 next=unsafe_position<OrderedNode>(unsafe_address(base+(current-1u64)*stride)).right;
            if(next==0u64){return current;}
            current=next;
        }
    }
    while(true){
        u64 next=unsafe_position<OrderedNode>(unsafe_address(base+(current-1u64)*stride)).left;
        if(next==0u64){return current;}
        current=next;
    }
}

u64 ordered_tree_neighbor(address records,u64 stride,u64 start,bool reverse) on cpu {
    u64 base=address_bits(records);
    OrderedNode first=unsafe_position<OrderedNode>(unsafe_address(base+(start-1u64)*stride));
    if(reverse){
        u64 current=first.left;
        if(current!=0u64){
            while(true){
                u64 next=unsafe_position<OrderedNode>(unsafe_address(base+(current-1u64)*stride)).right;
                if(next==0u64){return current;}
                current=next;
            }
        }
        u64 child=start;
        u64 parent=first.parent;
        while(parent!=0u64){
            OrderedNode row=unsafe_position<OrderedNode>(unsafe_address(base+(parent-1u64)*stride));
            if(row.right==child){return parent;}
            child=parent;
            parent=row.parent;
        }
        return 0u64;
    }
    u64 current=first.right;
    if(current!=0u64){
        while(true){
            u64 next=unsafe_position<OrderedNode>(unsafe_address(base+(current-1u64)*stride)).left;
            if(next==0u64){return current;}
            current=next;
        }
    }
    u64 child=start;
    u64 parent=first.parent;
    while(parent!=0u64){
        OrderedNode row=unsafe_position<OrderedNode>(unsafe_address(base+(parent-1u64)*stride));
        if(row.left==child){return parent;}
        child=parent;
        parent=row.parent;
    }
    return 0u64;
}

u64 ordered_tree_first(OrderedTree tree,u64 stride) on cpu {
    return ordered_tree_extremum(tree.records,stride,tree.root,false);
}

u64 ordered_tree_next(OrderedTree tree,u64 stride,u64 current) on cpu {
    return ordered_tree_neighbor(tree.records,stride,current,false);
}

void ordered_tree_resize(address owner,OrderedTree tree,u64 stride,u64 capacity) on cpu {
    let records = alloc_bytes(capacity * stride);
    if (tree.records != address()) {
        // Copy only live rows, outside the process heap lock.
        copy_bytes(records,tree.records,tree.count * stride);
        free_bytes(tree.records);
    }
    unsafe_position<OrderedTree>(owner).records = records;
    unsafe_position<OrderedTree>(owner).capacity = capacity;
}

void ordered_tree_grow(address owner, OrderedTree tree, u64 bytes, u64 required) on cpu requires nonzero(bytes) {
    let limit = 9223372036854775807u64 / bytes;
    if (required > limit) { abort_memory(); }
    let capacity = tree.capacity == 0u64 ? 4u64 : tree.capacity + min(tree.capacity,limit - tree.capacity);
    ordered_tree_resize(owner,tree,bytes,max(required,capacity));
}

extern "C" void fact_tree_clear(address owner) on cpu {
    address records = unsafe_position<OrderedTree>(owner).records;
    if (records != address()) { free_bytes(records); }
    unsafe_position<OrderedTree>(owner) = OrderedTree(address(),0u64,0u64,0u64);
}

void ordered_tree_reset(address owner) on cpu {
    unsafe_position<OrderedTree>(owner).root = 0u64;
    unsafe_position<OrderedTree>(owner).count = 0u64;
}

OrderedTree clone_storage(OrderedTree tree,u64 stride) on cpu {
    let records = alloc_bytes(tree.count * stride);
    return OrderedTree(records,tree.root,tree.count,tree.count);
}

void ordered_tree_copy(address original,address output,u64 stride) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(original);
    if (tree.count == 0u64) { return; }
    OrderedTree copy = clone_storage(tree,stride);
    copy_bytes(copy.records,tree.records,tree.count * stride);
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
    u64 base=address_bits(tree.records);
    u64 fresh=tree.count+1u64;
    unsafe_position<OrderedNode>(unsafe_address(base+(fresh-1u64)*stride))=OrderedNode(0u64,0u64,parent,1u64);
    if(parent==0u64){
        unsafe_position<OrderedTree>(owner).root=fresh;
    }else{
        address slot=unsafe_address(base+(parent-1u64)*stride);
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
        copy_bytes(offset(ordered_tree_row(tree.records,tree.stride,current),size_of<OrderedNode>()),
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
        copy_bytes(ordered_tree_row(tree.records,tree.stride,current),ordered_tree_row(tree.records,tree.stride,count),tree.stride);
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
    u64 base = address_bits(records);
    u64 hdr = size_of<OrderedNode>();
    while (current != 0u64) {
        u64 cell_addr = base + (current - 1u64) * stride;
        let entry = unsafe_address(cell_addr + hdr);
        order = compare(key,entry);
        if (order == 0) {
            return OrderedPlace(entry,last_parent,i32(0));
        }
        last_parent = current;
        OrderedNode links = unsafe_position<OrderedNode>(unsafe_address(cell_addr));
        current = order < 0 ? links.left : links.right;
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
        u64 base = address_bits(tree.records);
        u64 hdr = size_of<OrderedNode>();
        u64 child = lower;
        u64 above = unsafe_position<OrderedNode>(unsafe_address(base + (child - 1u64) * stride)).parent;
        while (above != 0u64) {
            u64 cell_addr = base + (above - 1u64) * stride;
            OrderedNode node = unsafe_position<OrderedNode>(unsafe_address(cell_addr));
            if (node.left == child) {
                address entry = unsafe_address(cell_addr + hdr);
                i32 order = compare(key,entry);
                if (order < 0) { break; }
                if (order == 0) {
                    position = above;
                    return OrderedPlace(entry,node.parent,i32(0));
                }
                lower = above;
            }
            child = above;
            above = node.parent;
        }
        start = unsafe_position<OrderedNode>(unsafe_address(base + (lower - 1u64) * stride)).right;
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
    u64 base = address_bits(tree.records);
    u64 at = reverse == 0 ? state.front : state.back;
    u64 cell = base + (at - 1u64) * stride;
    if (state.front == state.back) {
        state = FactCursor(0u64,0u64);
    } else if (reverse == 0) {
        OrderedNode first = unsafe_position<OrderedNode>(unsafe_address(cell));
        u64 next_at = first.right;
        if (next_at != 0u64) {
            while (true) {
                u64 l = unsafe_position<OrderedNode>(unsafe_address(base + (next_at - 1u64) * stride)).left;
                if (l == 0u64) { break; }
                next_at = l;
            }
        } else {
            u64 child = at;
            u64 parent = first.parent;
            while (parent != 0u64) {
                OrderedNode row = unsafe_position<OrderedNode>(unsafe_address(base + (parent - 1u64) * stride));
                if (row.left == child) { break; }
                child = parent;
                parent = row.parent;
            }
            next_at = parent;
        }
        state.front = next_at;
    } else {
        state.back = ordered_tree_neighbor(tree.records,stride,state.back,true);
    }
    unsafe_position<FactCursor>(cursor) = state;
    return unsafe_address(cell + size_of<OrderedNode>());
}


LinkedTree ordered_tree_link_sorted(address records,u64 stride,u64 first,u64 count,u64 parent) on cpu {
    if (count == 0u64) { return LinkedTree(0u64,0u64); }
    u64 base = address_bits(records);
    if (count == 1u64) {
        unsafe_position<OrderedNode>(unsafe_address(base + (first - 1u64) * stride)) = OrderedNode(0u64,0u64,parent,1u64);
        return LinkedTree(first,1u64);
    }
    if (count == 2u64) {
        u64 second = first + 1u64;
        unsafe_position<OrderedNode>(unsafe_address(base + (first - 1u64) * stride)) = OrderedNode(0u64,0u64,second,1u64);
        unsafe_position<OrderedNode>(unsafe_address(base + (second - 1u64) * stride)) = OrderedNode(first,0u64,parent,2u64);
        return LinkedTree(second,2u64);
    }
    let left_count = count / 2u64;
    let index = first + left_count;
    let left = ordered_tree_link_sorted(records,stride,first,left_count,index);
    let right = ordered_tree_link_sorted(records,stride,index + 1u64,count - left_count - 1u64,index);
    let height = 1u64 + max(left.height,right.height);
    unsafe_position<OrderedNode>(unsafe_address(base + (index - 1u64) * stride)) = OrderedNode(left.root,right.root,parent,height);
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
    if(left_count==1u64 && right_count==1u64){
        u64 hdr=size_of<OrderedNode>();
        return compare(
            unsafe_address(address_bits(first_tree.records)+(first_tree.root-1u64)*stride+hdr),
            unsafe_address(address_bits(second_tree.records)+(second_tree.root-1u64)*stride+hdr));
    }
    u64 remaining=min(left_count,right_count);
    if(remaining!=0u64){
        u64 first_base=address_bits(first_tree.records);
        u64 second_base=address_bits(second_tree.records);
        u64 hdr=size_of<OrderedNode>();
        u64 first=first_tree.root;
        while(true){
            u64 next=unsafe_position<OrderedNode>(unsafe_address(first_base+(first-1u64)*stride)).left;
            if(next==0u64){break;}
            first=next;
        }
        u64 second=second_tree.root;
        while(true){
            u64 next=unsafe_position<OrderedNode>(unsafe_address(second_base+(second-1u64)*stride)).left;
            if(next==0u64){break;}
            second=next;
        }
        while(true){
            u64 a_cell=first_base+(first-1u64)*stride;
            u64 b_cell=second_base+(second-1u64)*stride;
            let order=compare(unsafe_address(a_cell+hdr),unsafe_address(b_cell+hdr));
            if(order!=i32(0)){return order;}
            remaining-=1u64;
            if(remaining==0u64){break;}
            OrderedNode fa=unsafe_position<OrderedNode>(unsafe_address(a_cell));
            if(fa.right!=0u64){
                first=fa.right;
                while(true){
                    u64 next=unsafe_position<OrderedNode>(unsafe_address(first_base+(first-1u64)*stride)).left;
                    if(next==0u64){break;}
                    first=next;
                }
            }else{
                u64 child=first;
                u64 parent=fa.parent;
                while(parent!=0u64){
                    OrderedNode p=unsafe_position<OrderedNode>(unsafe_address(first_base+(parent-1u64)*stride));
                    if(p.left==child){break;}
                    child=parent;
                    parent=p.parent;
                }
                first=parent;
            }
            OrderedNode fb=unsafe_position<OrderedNode>(unsafe_address(b_cell));
            if(fb.right!=0u64){
                second=fb.right;
                while(true){
                    u64 next=unsafe_position<OrderedNode>(unsafe_address(second_base+(second-1u64)*stride)).left;
                    if(next==0u64){break;}
                    second=next;
                }
            }else{
                u64 child=second;
                u64 parent=fb.parent;
                while(parent!=0u64){
                    OrderedNode p=unsafe_position<OrderedNode>(unsafe_address(second_base+(parent-1u64)*stride));
                    if(p.left==child){break;}
                    child=parent;
                    parent=p.parent;
                }
                second=parent;
            }
        }
    }
    return left_count<right_count ? -i32(1) : i32(left_count>right_count);
}

address hash_slot_at(address entries,u64 index) on cpu {
    return offset(entries,index*size_of<HashSlot>());
}

address hash_table_probe(HashTable table,u64 key) on cpu {
    u64 hash=key^(key>>33u64);
    hash=hash*0xff51afd7ed558ccdu64;
    hash=hash^(hash>>33u64);
    u64 mask=table.capacity-1u64;
    u64 base=address_bits(table.entries);
    u64 at=hash&mask;
    while(true){
        address slot=unsafe_address(base+at*size_of<HashSlot>());
        HashSlot value=unsafe_position<HashSlot>(slot);
        if(value.value==0u64||value.key==key){return slot;}
        at=(at+1u64)&mask;
    }
}

void hash_table_grow(address owner,bool hashed) on cpu {
    HashTable table=unsafe_position<HashTable>(owner);
    u64 limit=9223372036854775807u64/size_of<HashSlot>();
    if(table.capacity>limit/2u64){abort_memory();}
    u64 capacity=table.capacity==0u64 ? 16u64 : table.capacity*2u64;
    address entries=alloc_zeroed(capacity*size_of<HashSlot>());
    u64 new_base=address_bits(entries);
    u64 old_base=address_bits(table.entries);
    u64 mask=capacity-1u64;
    u64 i=0u64;
    while(i<table.capacity){
        HashSlot item=unsafe_position<HashSlot>(unsafe_address(old_base+(i<<4u64)));
        if(item.value!=0u64){
            u64 at=0u64;
            if(hashed){
                at=item.key&mask;
            }else{
                u64 h=(item.key^(item.key>>16u64))*0x9e3779b97f4a7c15u64;
                at=(h^(h>>32u64))&mask;
            }
            while(unsafe_position<HashSlot>(unsafe_address(new_base+(at<<4u64))).value!=0u64){at=(at+1u64)&mask;}
            unsafe_position<HashSlot>(unsafe_address(new_base+(at<<4u64)))=item;
        }
        i+=1u64;
    }
    if(table.entries!=address()){free_bytes(table.entries);}
    unsafe_position<HashTable>(owner)=HashTable(entries,table.count,capacity);
}

u64 hash_table_find(address owner,u64 key) on cpu {
    HashTable table=unsafe_position<HashTable>(owner);
    if(table.capacity==0u64){return 0u64;}
    u64 h=(key^(key>>16u64))*0x9e3779b97f4a7c15u64;
    u64 mask=table.capacity-1u64;
    u64 base=address_bits(table.entries);
    u64 at=(h^(h>>32u64))&mask;
    while(true){
        HashSlot value=unsafe_position<HashSlot>(unsafe_address(base+(at<<4u64)));
        if(value.value==0u64||value.key==key){return value.value;}
        at=(at+1u64)&mask;
    }
}

u64 hash_table_bind(address owner,u64 key,u64 value) on cpu {
    HashTable table=unsafe_position<HashTable>(owner);
    if(table.count*2u64>=table.capacity){
        hash_table_grow(owner,false);
        table=unsafe_position<HashTable>(owner);
    }
    u64 h=(key^(key>>16u64))*0x9e3779b97f4a7c15u64;
    u64 mask=table.capacity-1u64;
    u64 base=address_bits(table.entries);
    u64 at=(h^(h>>32u64))&mask;
    while(true){
        address slot=unsafe_address(base+(at<<4u64));
        HashSlot existing=unsafe_position<HashSlot>(slot);
        if(existing.value==0u64||existing.key==key){
            if(existing.value==0u64){unsafe_position<HashTable>(owner).count=table.count+1u64;}
            unsafe_position<HashSlot>(slot)=HashSlot(key,value);
            return existing.value;
        }
        at=(at+1u64)&mask;
    }
}

void hash_table_drop(address owner) on cpu {
    address entries=unsafe_position<HashTable>(owner).entries;
    if(entries!=address()){free_bytes(entries);}
    unsafe_position<HashTable>(owner)=HashTable(address(),0u64,0u64);
}
