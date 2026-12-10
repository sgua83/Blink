module bootstrap.proof_facts;
import blink.windows.native_rows;
import bootstrap.fact_key;
import bootstrap.ordered_tree;

struct FactCell { OrderedNode node; FactKey key; };
struct AliasFactCell { OrderedNode node; FactKey key; u64 supports; };
struct DomainCell { OrderedNode node; IndexDomainKey key; };

u64 tree_stride<const DOMAIN:u32 in {0,1,2}>() on cpu {
    return DOMAIN==0 ? size_of<FactCell>() : DOMAIN==1 ? size_of<DomainCell>() : size_of<AliasFactCell>();
}

u64 tree_key_bytes<const DOMAIN:u32 in {0,1,2}>() on cpu {
    return DOMAIN==0 ? size_of<FactKey>() : DOMAIN==1 ? size_of<IndexDomainKey>() : size_of<FactKey>()+size_of<u64>();
}

i32 order_tree_key<const VIEW:u32,const DOMAIN:u32 in {0,1,2}>(address left,address right) on cpu {
    if(DOMAIN==1){return order_domain(left,right);}
    return order_fact<VIEW>(left,right);
}

// One-based node indices survive growth. The actual key occupies the
// aligned tail of each cell and is compared in place.
address offset(address base, u64 bytes) on cpu {
    return unsafe_address(address_bits(base) + bytes);
}

address node<const DOMAIN:u32 in {0,1,2}>(address records, u64 index) on cpu {
    return offset(records, (index - 1u64) * tree_stride<DOMAIN>());
}

address payload<const DOMAIN:u32 in {0,1,2}>(address records, u64 index) on cpu {
    return offset(node<DOMAIN>(records,index),size_of<OrderedNode>());
}

u64 extreme<const DOMAIN:u32 in {0,1,2}>(address records,u64 start,bool reverse) on cpu {
    return ordered_tree_extremum(records,tree_stride<DOMAIN>(),start,reverse);
}

u64 neighbor<const DOMAIN:u32 in {0,1,2}>(address records,u64 start,bool reverse) on cpu {
    return ordered_tree_neighbor(records,tree_stride<DOMAIN>(),start,reverse);
}

struct Search { u64 exact; u64 parent; i32 order; };

Search locate<const VIEW:u32,const DOMAIN:u32 in {0,1,2}>(address records, u64 root, address key) on cpu {
    u64 parent = 0u64;
    i32 order = i32(0);
    u64 current = root;
    u64 base = address_bits(records);
    u64 stride = tree_stride<DOMAIN>();
    u64 hdr = size_of<OrderedNode>();
    while (current != 0u64) {
        u64 cell_addr = base + (current - 1u64) * stride;
        order = order_tree_key<VIEW,DOMAIN>(key,unsafe_address(cell_addr + hdr));
        if (order == 0) {
            return Search(current,parent,i32(0));
        }
        parent = current;
        OrderedNode value = unsafe_position<OrderedNode>(unsafe_address(cell_addr));
        current = order < 0 ? value.left : value.right;
    }
    return Search(0u64,parent,order);
}

extern "C" void fact_tree_reserve(address owner,u64 count) on cpu {
    let tree = unsafe_position<OrderedTree>(owner);
    if (count <= tree.capacity) { return; }
    if (count > 9223372036854775807u64 / size_of<FactCell>()) { abort_memory(); }
    ordered_tree_resize(owner,tree,size_of<FactCell>(),count);
}

extern "C" void fact_tree_copy(address original, address output) on cpu {
    ordered_tree_copy(original,output,size_of<FactCell>());
}

// The wire reader writes into the next real cell and publishes it by insert.
address fact_tree_prepare_key(address owner) on cpu {
    return offset(ordered_tree_prepare(owner,size_of<FactCell>()),size_of<OrderedNode>());
}

address prepare_tree_key<const DOMAIN:u32 in {0,1}>(address owner) on cpu {
    return offset(ordered_tree_prepare(owner,tree_stride<DOMAIN>()),size_of<OrderedNode>());
}

u32 insert_key<const DOMAIN:u32 in {0,1}>(address owner,address key) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    Search place=locate<0,DOMAIN>(tree.records,tree.root,key);
    if(place.exact!=0u64){return 0;}
    address destination=prepare_tree_key<DOMAIN>(owner);
    if(destination!=key){copy_bytes(destination,key,tree_key_bytes<DOMAIN>());}
    ordered_tree_publish(owner,tree_stride<DOMAIN>(),place.parent,place.order);
    return 1;
}

extern "C" u32 fact_tree_insert(address owner,address key) on cpu {
    return insert_key<0>(owner,key);
}

extern "C" u32 fact_tree_remove(address owner, address key) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 index = locate<0,0>(tree.records,tree.root,key).exact;
    if (index == 0u64) { return 0; }
    ordered_tree_erase_index(owner,tree_stride<0>(),index);
    return 1;
}

extern "C" u32 fact_tree_contains(address owner, address key) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    return u32(locate<0,0>(tree.records,tree.root,key).exact != 0u64);
}

u32 fact_tree_contains_view(address owner,address key) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    return u32(locate<1,0>(tree.records,tree.root,key).exact!=0u64);
}

void retain_rows<const DOMAIN:u32 in {0,1}>(address owner, address context, cfn<u32,address,address> keep) on cpu
    requires nonzero(keep) {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 index = extreme<DOMAIN>(tree.records,tree.root,false);
    while (index != 0u64) {
        if (keep(context,payload<DOMAIN>(tree.records,index)) == 0) {
            index = ordered_tree_erase_index(owner,tree_stride<DOMAIN>(),index);
            tree = unsafe_position<OrderedTree>(owner);
        } else {
            index = neighbor<DOMAIN>(tree.records,index,false);
        }
    }
}

extern "C" void fact_tree_retain(address owner,address context,cfn<u32,address,address> keep) on cpu
    requires nonzero(keep) {
    retain_rows<0>(owner,context,keep);
}

FactCursor row_cursor<const DOMAIN:u32 in {0,1,2}>(address owner) on cpu {
    return ordered_tree_cursor(owner,tree_stride<DOMAIN>());
}

extern "C" FactCursor fact_tree_cursor(address owner) on cpu {
    return ordered_tree_cursor(owner,size_of<FactCell>());
}

u64 bound<const VIEW:u32,const DOMAIN:u32 in {0,1,2}>(address records, u64 root, FactBound limit, bool reverse) on cpu {
    if (limit.key == address()) { return extreme<DOMAIN>(records,root,reverse); }
    u64 result = 0u64;
    u64 current = root;
    u64 base = address_bits(records);
    u64 stride = tree_stride<DOMAIN>();
    u64 hdr = size_of<OrderedNode>();
    while (current != 0u64) {
        u64 cell = base + (current - 1u64) * stride;
        i32 order = order_tree_key<VIEW,DOMAIN>(limit.key,unsafe_address(cell + hdr));
        if (order == 0 && limit.exclusive == 0) { return current; }
        OrderedNode value = unsafe_position<OrderedNode>(unsafe_address(cell));
        if (reverse ? order > 0 : order < 0) {
            result = current;
            current = reverse ? value.right : value.left;
        } else {
            current = reverse ? value.left : value.right;
        }
    }
    return result;
}

FactCursor fact_range<const VIEW:u32>(address owner,FactBound start,FactBound end) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 first = bound<VIEW,0>(tree.records,tree.root,start,false);
    u64 last = bound<VIEW,0>(tree.records,tree.root,end,true);
    if (first == 0u64 || last == 0u64 || order_fact<0>(payload<0>(tree.records,first),payload<0>(tree.records,last)) > 0) {
        return FactCursor(0u64,0u64);
    }
    return FactCursor(first,last);
}

extern "C" FactCursor fact_tree_range(address owner,FactBound start,FactBound end) on cpu {
    return fact_range<0>(owner,start,end);
}

FactCursor fact_tree_range_view(address owner,FactBound start,FactBound end) on cpu {
    return fact_range<1>(owner,start,end);
}

u64 fact_kind_edge(OrderedTree tree,u32 kind,bool reverse) on cpu {
    u64 current = tree.root;
    u64 edge = 0u64;
    u64 base = address_bits(tree.records);
    u64 stride = size_of<FactCell>();
    u64 hdr = size_of<OrderedNode>();
    while (current != 0u64) {
        u64 cell = base + (current - 1u64) * stride;
        let tag = unsafe_position<u32>(unsafe_address(cell + hdr));
        let links = unsafe_position<OrderedNode>(unsafe_address(cell));
        if (reverse ? tag <= kind : tag >= kind) {
            edge = current;
            current = reverse ? links.right : links.left;
        } else {
            current = reverse ? links.left : links.right;
        }
    }
    return edge;
}

FactCursor fact_tree_kind_range(address owner,u32 first_kind,u32 last_kind) on cpu {
    // The key comparator orders the kind before any payload fields.
    let tree = unsafe_position<OrderedTree>(owner);
    let first = fact_kind_edge(tree,first_kind,false);
    if (first == 0u64 || unsafe_position<u32>(payload<0>(tree.records,first)) > last_kind) {
        return FactCursor(0u64,0u64);
    }
    return FactCursor(first,fact_kind_edge(tree,last_kind,true));
}

bool fact_tree_range_contains_view(address owner,FactBound start,FactBound end) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    u64 first=bound<1,0>(tree.records,tree.root,start,false);
    if(first==0u64){return false;}
    i32 order=order_fact<1>(end.key,payload<0>(tree.records,first));
    return order>0 || (order==0 && end.exclusive==0);
}

address head<const DOMAIN:u32 in {0,1}>(address records, FactCursor cursor) on cpu {
    if (cursor.front == 0u64) { return address(); }
    return payload<DOMAIN>(records,cursor.front);
}

FactCursor advance<const DOMAIN:u32 in {0,1,2}>(address records, FactCursor previous, bool reverse) on cpu {
    FactCursor state = previous;
    if (state.front == state.back) { return FactCursor(0u64,0u64); }
    if (reverse) {
        state.back = neighbor<DOMAIN>(records,state.back,true);
    } else {
        state.front = neighbor<DOMAIN>(records,state.front,false);
    }
    return state;
}

address next_key<const DOMAIN:u32 in {0,1,2}>(address owner, address cursor, u32 reverse) on cpu {
    return ordered_tree_step(owner,tree_stride<DOMAIN>(),cursor,reverse);
}

extern "C" address fact_tree_next(address owner,address cursor,u32 reverse) on cpu {
    return ordered_tree_step(owner,size_of<FactCell>(),cursor,reverse);
}

u32 store_alias_fact(address owner,address key,bool seed) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    Search place=locate<0,2>(tree.records,tree.root,key);
    if(place.exact!=0u64){
        if(seed){unsafe_position<AliasFactCell>(node<2>(tree.records,place.exact)).supports+=1u64;}
        return 0;
    }
    address cell=ordered_tree_prepare(owner,size_of<AliasFactCell>());
    copy_bytes(address_of(unsafe_position<AliasFactCell>(cell).key),key,size_of<FactKey>());
    unsafe_position<AliasFactCell>(cell).supports=1u64;
    ordered_tree_publish(owner,size_of<AliasFactCell>(),place.parent,place.order);
    return 1;
}

void sift_alias_cells(address records,u64 start,u64 end) on cpu {
    let stride = size_of<AliasFactCell>();
    let payload_bytes = tree_key_bytes<2>();
    u64 root = start;
    AliasFactCell saved = unsafe_position<AliasFactCell>(offset(records,root * stride));
    address saved_key = unsafe_address(address_bits(address_of(saved.key)));
    while (root < end / 2u64) {
        u64 child = root * 2u64 + 1u64;
        address left_cell = offset(records,child * stride);
        address best_cell = left_cell;
        if (child + 1u64 < end) {
            address right_cell = offset(records,(child + 1u64) * stride);
            if (order_fact<0>(offset(left_cell,size_of<OrderedNode>()),offset(right_cell,size_of<OrderedNode>())) < i32(0)) {
                child += 1u64;
                best_cell = right_cell;
            }
        }
        if (order_fact<0>(saved_key,offset(best_cell,size_of<OrderedNode>())) >= i32(0)) { break; }
        copy_bytes(offset(offset(records,root * stride),size_of<OrderedNode>()),
            offset(best_cell,size_of<OrderedNode>()),payload_bytes);
        root = child;
    }
    copy_bytes(offset(offset(records,root * stride),size_of<OrderedNode>()),saved_key,payload_bytes);
}

void sort_collapse_alias_cells(address owner) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    u64 count = tree.count;
    if (count <= 1u64) { return; }
    let stride = size_of<AliasFactCell>();
    let payload_bytes = tree_key_bytes<2>();
    if (count <= 16u64) {
        u64 i = 1u64;
        while (i < count) {
            AliasFactCell cur = unsafe_position<AliasFactCell>(offset(tree.records,i * stride));
            address cur_key = unsafe_address(address_bits(address_of(cur.key)));
            u64 j = i;
            while (j > 0u64) {
                address prev_cell = offset(tree.records,(j - 1u64) * stride);
                if (order_fact<0>(offset(prev_cell,size_of<OrderedNode>()),cur_key) <= i32(0)) { break; }
                copy_bytes(offset(offset(tree.records,j * stride),size_of<OrderedNode>()),
                    offset(prev_cell,size_of<OrderedNode>()),payload_bytes);
                j -= 1u64;
            }
            if (j != i) {
                copy_bytes(offset(offset(tree.records,j * stride),size_of<OrderedNode>()),cur_key,payload_bytes);
            }
            i += 1u64;
        }
    } else {
        u64 root = count / 2u64;
        while (root > 0u64) {
            root -= 1u64;
            sift_alias_cells(tree.records,root,count);
        }
        u64 end = count;
        while (end > 1u64) {
            end -= 1u64;
            AliasFactCell top = unsafe_position<AliasFactCell>(tree.records);
            address last_cell = offset(tree.records,end * stride);
            copy_bytes(offset(tree.records,size_of<OrderedNode>()),offset(last_cell,size_of<OrderedNode>()),payload_bytes);
            copy_bytes(offset(last_cell,size_of<OrderedNode>()),
                unsafe_address(address_bits(address_of(top.key))),payload_bytes);
            sift_alias_cells(tree.records,0u64,end);
        }
    }
    u64 write = 1u64;
    u64 read = 1u64;
    while (read < count) {
        address prev_cell = offset(tree.records,(write - 1u64) * stride);
        address cur_cell = offset(tree.records,read * stride);
        if (order_fact<0>(offset(prev_cell,size_of<OrderedNode>()),offset(cur_cell,size_of<OrderedNode>())) == i32(0)) {
            unsafe_position<AliasFactCell>(prev_cell).supports += unsafe_position<AliasFactCell>(cur_cell).supports;
        } else {
            if (write != read) {
                copy_bytes(offset(offset(tree.records,write * stride),size_of<OrderedNode>()),
                    offset(cur_cell,size_of<OrderedNode>()),payload_bytes);
            }
            write += 1u64;
        }
        read += 1u64;
    }
    unsafe_position<OrderedTree>(owner).count = write;
}

void merge_alias_flat_run(inout OrderedTree ordered,OrderedTree source) on cpu {
    let stride = size_of<AliasFactCell>();
    let total = ordered.count + source.count;
    // Merge both sorted flat runs from the tail so ordered grows in place.
    u64 src = source.count;
    u64 remaining = ordered.count;
    u64 write = total + 1u64;
    while (remaining != 0u64 && src != 0u64) {
        let original = payload<2>(ordered.records,remaining);
        let moved = payload<2>(source.records,src);
        let order = order_fact<0>(original,moved);
        write -= 1u64;
        let destination = payload<2>(ordered.records,write);
        if (order > 0) {
            copy_bytes(destination,original,tree_key_bytes<2>());
        } else {
            u64 orig_supports = order == 0 ? unsafe_position<AliasFactCell>(node<2>(ordered.records,remaining)).supports : 0u64;
            copy_bytes(destination,moved,tree_key_bytes<2>());
            src -= 1u64;
            if (order == 0) {
                unsafe_position<AliasFactCell>(node<2>(ordered.records,write)).supports += orig_supports;
            }
        }
        if (order >= 0) { remaining -= 1u64; }
    }
    while (src != 0u64) {
        write -= 1u64;
        copy_bytes(payload<2>(ordered.records,write),payload<2>(source.records,src),tree_key_bytes<2>());
        src -= 1u64;
    }
    // Equal keys collapse into the written tail. The remaining prefix is already ordered.
    let written = total + 1u64 - write;
    let first = remaining + 1u64;
    if (write != first) {
        copy_bytes(node<2>(ordered.records,first),node<2>(ordered.records,write),written * stride);
    }
    ordered.count = remaining + written;
}

extern "C" void alias_facts_build(address owner,address changed,address facts,address roots,
    cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup) {
    ordered_tree_reset(owner);
    ordered_tree_reset(changed);
    FactCursor cursor = fact_tree_cursor(facts);
    let extent = unsafe_position<OrderedTree>(facts).count;
    let stride = size_of<AliasFactCell>();
    FactKey key;
    let output = unsafe_address(address_bits(address_of(key)));
    while (true) {
        let fact = fact_tree_next(facts,address_of(cursor),0);
        if (fact == address()) { break; }
        if (unsafe_position<FactKind>(fact) == FactKind::Equal) { continue; }
        rename_fact_key(fact,output,roots,lookup);
        if (order_fact<0>(fact,output) != 0) {
            let cell = ordered_tree_prepare(changed,stride);
            copy_bytes(offset(cell,size_of<OrderedNode>()),output,size_of<FactKey>());
            unsafe_position<AliasFactCell>(cell).supports = 1u64;
            unsafe_position<OrderedTree>(changed).count += 1u64;
            continue;
        }
        let storage = unsafe_position<OrderedTree>(owner);
        if (storage.count == 0u64 && storage.capacity < extent) {
            ordered_tree_resize(owner,storage,stride,extent);
        }
        let cell = ordered_tree_row(unsafe_position<OrderedTree>(owner).records,stride,storage.count+1u64);
        copy_bytes(offset(cell,size_of<OrderedNode>()),output,size_of<FactKey>());
        unsafe_position<AliasFactCell>(cell).supports = 1u64;
        unsafe_position<OrderedTree>(owner).count += 1u64;
    }
    if (unsafe_position<OrderedTree>(changed).count != 0u64) {
        sort_collapse_alias_cells(changed);
    }
    if (unsafe_position<OrderedTree>(owner).count == 0u64) {
        let renamed = unsafe_position<OrderedTree>(changed);
        if (renamed.count != 0u64) {
            let linked = ordered_tree_link_sorted(renamed.records,stride,1u64,renamed.count,0u64);
            unsafe_position<OrderedTree>(changed).root = linked.root;
        }
        let empty = unsafe_position<OrderedTree>(owner);
        unsafe_position<OrderedTree>(owner) = unsafe_position<OrderedTree>(changed);
        unsafe_position<OrderedTree>(changed) = empty;
        return;
    }
    if (unsafe_position<OrderedTree>(changed).count != 0u64) {
        merge_alias_flat_run(unsafe_position<OrderedTree>(owner),unsafe_position<OrderedTree>(changed));
    }
    let tree = unsafe_position<OrderedTree>(owner);
    let linked = ordered_tree_link_sorted(tree.records,stride,1u64,tree.count,0u64);
    unsafe_position<OrderedTree>(owner).root = linked.root;
}

extern "C" u32 alias_facts_insert(address owner,address fact,address roots,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup) {
    if(unsafe_position<FactKind>(fact)==FactKind::Equal){return 0;}
    FactKey key;
    address output=unsafe_address(address_bits(address_of(key)));
    rename_fact_key(fact,output,roots,lookup);
    return store_alias_fact(owner,output,false);
}

extern "C" void alias_facts_remove(address owner,address fact,address roots,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup) {
    if(unsafe_position<FactKind>(fact)==FactKind::Equal){return;}
    FactKey key;
    address output=unsafe_address(address_bits(address_of(key)));
    rename_fact_key(fact,output,roots,lookup);
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    u64 index=locate<0,2>(tree.records,tree.root,output).exact;
    if(index==0u64){return;}
    address cell=node<2>(tree.records,index);
    if(unsafe_position<AliasFactCell>(cell).supports>1u64){
        unsafe_position<AliasFactCell>(cell).supports-=1u64;
    }else{
        ordered_tree_erase_index(owner,tree_stride<2>(),index);
    }
}

FactCursor conflict_fact_cursor(address owner,u32 aliases) on cpu {
    return aliases==0 ? row_cursor<0>(owner) : row_cursor<2>(owner);
}

address conflict_fact_next(address owner,address cursor,u32 aliases) on cpu {
    return aliases==0 ? next_key<0>(owner,cursor,0) : next_key<2>(owner,cursor,0);
}

address conflict_fact_select(address owner,address view,u32 preceding,u32 aliases) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    FactBound limit=FactBound(view,0);
    if(aliases==0){
        u64 index=bound<1,0>(tree.records,tree.root,limit,preceding!=0);
        return index==0u64 ? address() : payload<0>(tree.records,index);
    }
    u64 index=bound<1,2>(tree.records,tree.root,limit,preceding!=0);
    return index==0u64 ? address() : payload<2>(tree.records,index);
}

bool conflict_fact_contains(address owner,address view,u32 aliases) on cpu {
    if(aliases==0){return fact_tree_contains_view(owner,view)!=0;}
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    return locate<1,2>(tree.records,tree.root,view).exact!=0u64;
}

u64 step_forward<const DOMAIN:u32 in {0,1,2}>(u64 base,u64 at) on cpu {
    u64 stride = tree_stride<DOMAIN>();
    OrderedNode cur = unsafe_position<OrderedNode>(unsafe_address(base + (at - 1u64) * stride));
    u64 next_at = cur.right;
    if (next_at != 0u64) {
        while (true) {
            u64 l = unsafe_position<OrderedNode>(unsafe_address(base + (next_at - 1u64) * stride)).left;
            if (l == 0u64) { return next_at; }
            next_at = l;
        }
    }
    u64 child = at;
    u64 parent = cur.parent;
    while (parent != 0u64) {
        OrderedNode row = unsafe_position<OrderedNode>(unsafe_address(base + (parent - 1u64) * stride));
        if (row.left == child) { return parent; }
        child = parent;
        parent = row.parent;
    }
    return 0u64;
}

// Modes are union (0), intersection (1) and left difference (2).
address merge_keys<const DOMAIN:u32 in {0,1}>(address left,address right,address left_cursor,address right_cursor,u32 operation) on cpu {
    OrderedTree a = unsafe_position<OrderedTree>(left);
    OrderedTree b = unsafe_position<OrderedTree>(right);
    u64 a_base = address_bits(a.records);
    u64 b_base = address_bits(b.records);
    u64 stride = tree_stride<DOMAIN>();
    u64 hdr = size_of<OrderedNode>();
    FactCursor x = unsafe_position<FactCursor>(left_cursor);
    FactCursor y = unsafe_position<FactCursor>(right_cursor);
    while (true) {
        if (x.front == 0u64) {
            if (operation != 0 || y.front == 0u64) {
                unsafe_position<FactCursor>(left_cursor) = x;
                unsafe_position<FactCursor>(right_cursor) = y;
                return address();
            }
            address second = unsafe_address(b_base + (y.front - 1u64) * stride + hdr);
            y = y.front == y.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<DOMAIN>(b_base,y.front),y.back);
            unsafe_position<FactCursor>(left_cursor) = x;
            unsafe_position<FactCursor>(right_cursor) = y;
            return second;
        }
        if (y.front == 0u64) {
            if (operation == 1) {
                unsafe_position<FactCursor>(left_cursor) = x;
                unsafe_position<FactCursor>(right_cursor) = y;
                return address();
            }
            address first = unsafe_address(a_base + (x.front - 1u64) * stride + hdr);
            x = x.front == x.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<DOMAIN>(a_base,x.front),x.back);
            unsafe_position<FactCursor>(left_cursor) = x;
            unsafe_position<FactCursor>(right_cursor) = y;
            return first;
        }
        address first = unsafe_address(a_base + (x.front - 1u64) * stride + hdr);
        address second = unsafe_address(b_base + (y.front - 1u64) * stride + hdr);
        i32 order = order_tree_key<0,DOMAIN>(first,second);
        if (order <= 0) {
            x = x.front == x.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<DOMAIN>(a_base,x.front),x.back);
        }
        if (order >= 0) {
            y = y.front == y.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<DOMAIN>(b_base,y.front),y.back);
        }
        if (order == 0 ? operation != 2 : order < 0 ? operation != 1 : operation == 0) {
            unsafe_position<FactCursor>(left_cursor) = x;
            unsafe_position<FactCursor>(right_cursor) = y;
            return order <= 0 ? first : second;
        }
    }
}

extern "C" address fact_tree_merge(address left,address right,address cursors,u32 operation) on cpu {
    return merge_keys<0>(left,right,cursors,unsafe_address(address_bits(cursors) + size_of<FactCursor>()),operation);
}

void fact_tree_append_sorted(address output,address key) on cpu {
    let cell = ordered_tree_prepare(output,size_of<FactCell>());
    copy_bytes(offset(cell,size_of<OrderedNode>()),key,size_of<FactKey>());
    unsafe_position<OrderedTree>(output).count += 1u64;
}

void fact_tree_finish_sorted(address output) on cpu {
    let tree = unsafe_position<OrderedTree>(output);
    let linked = ordered_tree_link_sorted(tree.records,size_of<FactCell>(),1u64,tree.count,0u64);
    unsafe_position<OrderedTree>(output).root = linked.root;
}

void fact_tree_append_reserved(address output,address key) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(output);
    u64 next = tree.count + 1u64;
    if (tree.count == tree.capacity) {
        ordered_tree_grow(output,tree,size_of<FactCell>(),next);
        tree = unsafe_position<OrderedTree>(output);
    }
    copy_bytes(unsafe_address(address_bits(tree.records) + tree.count * size_of<FactCell>() + size_of<OrderedNode>()),key,size_of<FactKey>());
    unsafe_position<OrderedTree>(output).count = next;
}

void collect_drain_cursor(OrderedTree src,FactCursor cur,address output) on cpu {
    u64 base = address_bits(src.records);
    u64 stride = size_of<FactCell>();
    u64 hdr = size_of<OrderedNode>();
    FactCursor x = cur;
    while (x.front != 0u64) {
        fact_tree_append_reserved(output,unsafe_address(base + (x.front - 1u64) * stride + hdr));
        x = x.front == x.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<0>(base,x.front),x.back);
    }
}

void collect_merge_linear(OrderedTree a,OrderedTree b,FactCursor left_cur,FactCursor right_cur,u32 operation,address output) on cpu {
    u64 a_base = address_bits(a.records);
    u64 b_base = address_bits(b.records);
    u64 stride = size_of<FactCell>();
    u64 hdr = size_of<OrderedNode>();
    FactCursor x = left_cur;
    FactCursor y = right_cur;
    while (x.front != 0u64 && y.front != 0u64) {
        address first = unsafe_address(a_base + (x.front - 1u64) * stride + hdr);
        address second = unsafe_address(b_base + (y.front - 1u64) * stride + hdr);
        i32 order = order_fact<0>(first,second);
        if (order <= 0) { x = x.front == x.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<0>(a_base,x.front),x.back); }
        if (order >= 0) { y = y.front == y.back ? FactCursor(0u64,0u64) : FactCursor(step_forward<0>(b_base,y.front),y.back); }
        if (order == 0 ? operation != 2 : order < 0 ? operation != 1 : operation == 0) {
            fact_tree_append_reserved(output,order <= 0 ? first : second);
        }
    }
    if (operation != 1) { collect_drain_cursor(a,x,output); }
    if (operation == 0) { collect_drain_cursor(b,y,output); }
}

extern "C" void fact_tree_collect_merge(address left,address right,address cursors,u32 operation,address output) on cpu {
    OrderedTree a = unsafe_position<OrderedTree>(left);
    OrderedTree b = unsafe_position<OrderedTree>(right);
    address right_cursor = offset(cursors,size_of<FactCursor>());
    FactCursor x = unsafe_position<FactCursor>(cursors);
    FactCursor y = unsafe_position<FactCursor>(right_cursor);
    unsafe_position<FactCursor>(cursors) = FactCursor(0u64,0u64);
    unsafe_position<FactCursor>(right_cursor) = FactCursor(0u64,0u64);
    collect_merge_linear(a,b,x,y,operation,output);
    fact_tree_finish_sorted(output);
}

i32 compare_trees<const DOMAIN:u32 in {0,1}>(address left,address right) on cpu {
    if (left == right) { return i32(0); }
    OrderedTree a = unsafe_position<OrderedTree>(left);
    OrderedTree b = unsafe_position<OrderedTree>(right);
    if (a.records == b.records && a.root == b.root && a.count == b.count) { return i32(0); }
    u64 remaining = min(a.count,b.count);
    if (remaining != 0u64) {
        u64 first = extreme<DOMAIN>(a.records,a.root,false);
        u64 second = extreme<DOMAIN>(b.records,b.root,false);
        while (true) {
            i32 order = order_tree_key<0,DOMAIN>(payload<DOMAIN>(a.records,first),payload<DOMAIN>(b.records,second));
            if (order != i32(0)) { return order; }
            remaining -= 1u64;
            if (remaining == 0u64) { break; }
            first = neighbor<DOMAIN>(a.records,first,false);
            second = neighbor<DOMAIN>(b.records,second,false);
        }
    }
    return a.count < b.count ? -i32(1) : i32(a.count > b.count);
}

extern "C" i32 fact_tree_compare(address left,address right) on cpu {
    return compare_trees<0>(left,right);
}

extern "C" u64 fact_tree_union_count(address left,address right) on cpu {
    OrderedTree a = unsafe_position<OrderedTree>(left);
    OrderedTree b = unsafe_position<OrderedTree>(right);
    if (a.count > b.count) {
        let swap = a;
        a = b;
        b = swap;
    }
    if (a.count == 0u64 || left == right) { return b.count; }
    u64 a_base = address_bits(a.records);
    u64 b_base = address_bits(b.records);
    u64 stride = size_of<FactCell>();
    u64 hdr = size_of<OrderedNode>();
    u64 count = a.count+b.count;
    // A sparse input can count matches without walking the untouched keys.
    if (a.count <= b.count / max(1u64,unsafe_position<OrderedNode>(unsafe_address(b_base + (b.root - 1u64) * stride)).height)) {
        u64 i = 0u64;
        while (i < a.count) {
            if (locate<0,0>(b.records,b.root,unsafe_address(a_base + i * stride + hdr)).exact != 0u64) {
                count-=1u64;
            }
            i += 1u64;
        }
        return count;
    }
    u64 first = extreme<0>(a.records,a.root,false);
    u64 second = extreme<0>(b.records,b.root,false);
    while (first != 0u64 && second != 0u64) {
        i32 order=order_fact<0>(unsafe_address(a_base + (first - 1u64) * stride + hdr),unsafe_address(b_base + (second - 1u64) * stride + hdr));
        if (order == 0) { count-=1u64; }
        if (order <= 0) { first=step_forward<0>(a_base,first); }
        if (order >= 0) { second=step_forward<0>(b_base,second); }
    }
    return count;
}

u64 fact_extend_one(address output,address key,u64 lower) on cpu {
    OrderedTree dst = unsafe_position<OrderedTree>(output);
    u64 start = dst.root;
    u64 anchor = lower;
    i32 side = i32(0);
    if (anchor != 0u64) {
        u64 child = anchor;
        u64 above = unsafe_position<OrderedNode>(node<0>(dst.records,child)).parent;
        while (above != 0u64) {
            OrderedNode links = unsafe_position<OrderedNode>(node<0>(dst.records,above));
            if (links.left == child) {
                i32 order = order_fact<0>(key,payload<0>(dst.records,above));
                if (order < 0) { break; }
                if (order == 0) { return above; }
                anchor = above;
            }
            child = above;
            above = links.parent;
        }
        start = unsafe_position<OrderedNode>(node<0>(dst.records,anchor)).right;
        side = i32(1);
    }
    Search place = locate<0,0>(dst.records,start,key);
    if (place.exact != 0u64) { return place.exact; }
    u64 parent = place.parent != 0u64 ? place.parent : anchor;
    i32 order = place.parent != 0u64 ? place.order : side;
    let slot = ordered_tree_insert_slot(output,size_of<FactCell>(),parent,order);
    copy_bytes(slot,key,size_of<FactKey>());
    return dst.count + 1u64;
}

extern "C" void fact_tree_extend_ordered(address output,address source,u64 count) on cpu {
    let tree = unsafe_position<OrderedTree>(output);
    OrderedTree src = unsafe_position<OrderedTree>(source);
    if (src.count == 0u64) { return; }
    if (tree.count != 0u64 && src.count * 4u64 >= tree.count) {
        let capacity = max(count,tree.count + src.count);
        if (capacity > 9223372036854775807u64 / size_of<FactCell>()) { abort_memory(); }
        let merged = alloc_bytes(capacity * size_of<FactCell>());
        u64 t_base = address_bits(tree.records);
        u64 s_base = address_bits(src.records);
        u64 m_base = address_bits(merged);
        u64 stride = size_of<FactCell>();
        u64 hdr = size_of<OrderedNode>();
        u64 x = extreme<0>(tree.records,tree.root,false);
        u64 y = extreme<0>(src.records,src.root,false);
        u64 written = 0u64;
        while (x != 0u64 && y != 0u64) {
            let a = unsafe_address(t_base + (x - 1u64) * stride + hdr);
            let b = unsafe_address(s_base + (y - 1u64) * stride + hdr);
            let order = order_fact<0>(a,b);
            copy_bytes(unsafe_address(m_base + written * stride + hdr),order <= i32(0) ? a : b,size_of<FactKey>());
            written += 1u64;
            if (order <= i32(0)) { x = step_forward<0>(t_base,x); }
            if (order >= i32(0)) { y = step_forward<0>(s_base,y); }
        }
        while (x != 0u64) {
            copy_bytes(unsafe_address(m_base + written * stride + hdr),unsafe_address(t_base + (x - 1u64) * stride + hdr),size_of<FactKey>());
            written += 1u64;
            x = step_forward<0>(t_base,x);
        }
        while (y != 0u64) {
            copy_bytes(unsafe_address(m_base + written * stride + hdr),unsafe_address(s_base + (y - 1u64) * stride + hdr),size_of<FactKey>());
            written += 1u64;
            y = step_forward<0>(s_base,y);
        }
        let linked = ordered_tree_link_sorted(merged,size_of<FactCell>(),1u64,written,0u64);
        if (tree.records != address()) { free_bytes(tree.records); }
        unsafe_position<OrderedTree>(output) = OrderedTree(merged,linked.root,written,capacity);
        return;
    }
    if (count > tree.capacity) {
        ordered_tree_grow(output,tree,size_of<FactCell>(),count);
    }
    u64 cur = extreme<0>(src.records,src.root,false);
    u64 position = 0u64;
    while (cur != 0u64) {
        position = fact_extend_one(output,payload<0>(src.records,cur),position);
        cur = neighbor<0>(src.records,cur,false);
    }
}

void fact_slice_grow(address owner,u64 required) on cpu {
    FactSlice slice = unsafe_position<FactSlice>(owner);
    let limit = 9223372036854775807u64 / size_of<FactKey>();
    if (required > limit) { abort_memory(); }
    let grown = slice.capacity == 0u64 ? 8u64 : slice.capacity + min(slice.capacity,limit - slice.capacity);
    let capacity = max(required,grown);
    let keys = alloc_bytes(capacity * size_of<FactKey>());
    if (slice.keys != address()) {
        copy_bytes(keys,slice.keys,slice.count * size_of<FactKey>());
        free_bytes(slice.keys);
    }
    unsafe_position<FactSlice>(owner).keys = keys;
    unsafe_position<FactSlice>(owner).capacity = capacity;
}

extern "C" void fact_slice_push(address owner,address key) on cpu {
    FactSlice slice = unsafe_position<FactSlice>(owner);
    if (slice.count == slice.capacity) {
        fact_slice_grow(owner,slice.count + 1u64);
        slice = unsafe_position<FactSlice>(owner);
    }
    copy_bytes(offset(slice.keys,slice.count * size_of<FactKey>()),key,size_of<FactKey>());
    unsafe_position<FactSlice>(owner).count = slice.count + 1u64;
}

extern "C" void fact_slice_clear(address owner) on cpu {
    address keys = unsafe_position<FactSlice>(owner).keys;
    if (keys != address()) { free_bytes(keys); }
    unsafe_position<FactSlice>(owner) = FactSlice(address(),0u64,0u64);
}

void sift_fact_slice(address keys,u64 start,u64 end) on cpu {
    let stride = size_of<FactKey>();
    u64 root = start;
    FactKey saved = unsafe_position<FactKey>(offset(keys,root * stride));
    address saved_key = unsafe_address(address_bits(address_of(saved)));
    while (root < end / 2u64) {
        u64 child = root * 2u64 + 1u64;
        address left = offset(keys,child * stride);
        address best = left;
        if (child + 1u64 < end) {
            address right = offset(keys,(child + 1u64) * stride);
            if (order_fact<0>(left,right) < i32(0)) {
                child += 1u64;
                best = right;
            }
        }
        if (order_fact<0>(saved_key,best) >= i32(0)) { break; }
        copy_bytes(offset(keys,root * stride),best,stride);
        root = child;
    }
    copy_bytes(offset(keys,root * stride),saved_key,stride);
}

extern "C" void fact_slice_sort_unique(address owner) on cpu {
    FactSlice slice = unsafe_position<FactSlice>(owner);
    u64 count = slice.count;
    if (count <= 1u64) { return; }
    let stride = size_of<FactKey>();
    if (count <= 16u64) {
        u64 i = 1u64;
        while (i < count) {
            FactKey cur = unsafe_position<FactKey>(offset(slice.keys,i * stride));
            address cur_key = unsafe_address(address_bits(address_of(cur)));
            u64 j = i;
            while (j > 0u64) {
                address prev = offset(slice.keys,(j - 1u64) * stride);
                if (order_fact<0>(prev,cur_key) <= i32(0)) { break; }
                copy_bytes(offset(slice.keys,j * stride),prev,stride);
                j -= 1u64;
            }
            if (j != i) {
                copy_bytes(offset(slice.keys,j * stride),cur_key,stride);
            }
            i += 1u64;
        }
    } else {
        u64 root = count / 2u64;
        while (root > 0u64) {
            root -= 1u64;
            sift_fact_slice(slice.keys,root,count);
        }
        u64 end = count;
        while (end > 1u64) {
            end -= 1u64;
            FactKey top = unsafe_position<FactKey>(slice.keys);
            address last = offset(slice.keys,end * stride);
            copy_bytes(slice.keys,last,stride);
            copy_bytes(last,unsafe_address(address_bits(address_of(top))),stride);
            sift_fact_slice(slice.keys,0u64,end);
        }
    }
    u64 write = 1u64;
    u64 read = 1u64;
    while (read < count) {
        address prev = offset(slice.keys,(write - 1u64) * stride);
        address cur = offset(slice.keys,read * stride);
        if (order_fact<0>(prev,cur) != i32(0)) {
            if (write != read) {
                copy_bytes(offset(slice.keys,write * stride),cur,stride);
            }
            write += 1u64;
        }
        read += 1u64;
    }
    unsafe_position<FactSlice>(owner).count = write;
}

extern "C" void fact_tree_from_sorted_slice(address slice_owner,address output) on cpu {
    FactSlice slice = unsafe_position<FactSlice>(slice_owner);
    ordered_tree_reset(output);
    if (slice.count == 0u64) { return; }
    fact_tree_reserve(output,slice.count);
    OrderedTree tree = unsafe_position<OrderedTree>(output);
    let stride = size_of<FactKey>();
    u64 i = 0u64;
    while (i < slice.count) {
        copy_bytes(payload<0>(tree.records,i + 1u64),offset(slice.keys,i * stride),stride);
        i += 1u64;
    }
    unsafe_position<OrderedTree>(output).count = slice.count;
    fact_tree_finish_sorted(output);
}

extern "C" void fact_tree_merge_sorted_slice(address owner,address incoming_owner) on cpu {
    FactSlice incoming = unsafe_position<FactSlice>(incoming_owner);
    if (incoming.count == 0u64) { return; }
    OrderedTree tree = unsafe_position<OrderedTree>(owner);
    if (tree.count == 0u64) {
        fact_tree_from_sorted_slice(incoming_owner,owner);
        return;
    }
    let key_stride = size_of<FactKey>();
    if (incoming.count * 4u64 < tree.count) {
        u64 pos = 0u64;
        u64 i = 0u64;
        while (i < incoming.count) {
            pos = fact_extend_one(owner,offset(incoming.keys,i * key_stride),pos);
            i += 1u64;
        }
        return;
    }
    u64 capacity = tree.count + incoming.count;
    if (capacity > 9223372036854775807u64 / size_of<FactCell>()) { abort_memory(); }
    let merged = alloc_bytes(capacity * size_of<FactCell>());
    u64 x = extreme<0>(tree.records,tree.root,false);
    u64 y = 0u64;
    u64 written = 0u64;
    while (x != 0u64 && y < incoming.count) {
        let a = payload<0>(tree.records,x);
        let b = offset(incoming.keys,y * key_stride);
        let order = order_fact<0>(a,b);
        written += 1u64;
        copy_bytes(payload<0>(merged,written),order <= i32(0) ? a : b,key_stride);
        if (order <= i32(0)) { x = neighbor<0>(tree.records,x,false); }
        if (order >= i32(0)) { y += 1u64; }
    }
    while (x != 0u64) {
        written += 1u64;
        copy_bytes(payload<0>(merged,written),payload<0>(tree.records,x),key_stride);
        x = neighbor<0>(tree.records,x,false);
    }
    while (y < incoming.count) {
        written += 1u64;
        copy_bytes(payload<0>(merged,written),offset(incoming.keys,y * key_stride),key_stride);
        y += 1u64;
    }
    let linked = ordered_tree_link_sorted(merged,size_of<FactCell>(),1u64,written,0u64);
    if (tree.records != address()) { free_bytes(tree.records); }
    unsafe_position<OrderedTree>(owner) = OrderedTree(merged,linked.root,written,capacity);
}

extern "C" u32 fact_tree_relation(address left, address right, u32 subset) on cpu {
    OrderedTree a = unsafe_position<OrderedTree>(left);
    OrderedTree b = unsafe_position<OrderedTree>(right);
    if (subset != 0 && a.count > b.count) { return 0; }
    if (subset == 0 && a.count > b.count) {
        OrderedTree temporary = a;
        a = b;
        b = temporary;
    }
    if (a.count == 0u64) { return 1; }
    if (b.count == 0u64) { return u32(subset == 0); }
    u64 x = extreme<0>(a.records,a.root,false);
    // A sparse operand can probe the other root without walking its full order.
    if (a.count <= b.count / max(1u64,unsafe_position<OrderedNode>(node<0>(b.records,b.root)).height)) {
        while (x != 0u64) {
            bool found = locate<0,0>(b.records,b.root,payload<0>(a.records,x)).exact != 0u64;
            if (found != (subset != 0)) { return 0; }
            x = neighbor<0>(a.records,x,false);
        }
        return 1;
    }
    u64 y = extreme<0>(b.records,b.root,false);
    while (x != 0u64 && y != 0u64) {
        i32 order = order_fact<0>(payload<0>(a.records,x),payload<0>(b.records,y));
        if (order == 0 && subset == 0 || order < 0 && subset != 0) { return 0; }
        if (order <= 0) { x = neighbor<0>(a.records,x,false); }
        if (order >= 0) { y = neighbor<0>(b.records,y,false); }
    }
    return u32(subset == 0 || x == 0u64);
}

extern "C" void domain_tree_copy(address original,address output) on cpu {
    ordered_tree_copy(original,output,tree_stride<1>());
}

extern "C" address domain_tree_key_slot(address owner) on cpu {
    return prepare_tree_key<1>(owner);
}

extern "C" u32 domain_tree_insert(address owner,address key) on cpu {
    return insert_key<1>(owner,key);
}

extern "C" u32 domain_tree_contains(address owner,address key) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    return u32(locate<0,1>(tree.records,tree.root,key).exact!=0u64);
}

extern "C" u32 domain_tree_contains_range(address owner,address start,address end) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    u64 first=bound<0,1>(tree.records,tree.root,FactBound(start,0),false);
    return u32(first!=0u64&&order_domain(payload<1>(tree.records,first),end)<=i32(0));
}

extern "C" void domain_tree_append(address owner,address incoming) on cpu {
    OrderedTree source=unsafe_position<OrderedTree>(incoming);
    if(source.count==0u64){return;}
    if(unsafe_position<OrderedTree>(owner).count==0u64){
        fact_tree_clear(owner);
        unsafe_position<OrderedTree>(owner)=source;
        unsafe_position<OrderedTree>(incoming)=OrderedTree(address(),0u64,0u64,0u64);
        return;
    }
    FactCursor cursor=row_cursor<1>(incoming);
    while(true){
        address key=next_key<1>(incoming,address_of(cursor),0);
        if(key==address()){break;}
        insert_key<1>(owner,key);
    }
    fact_tree_clear(incoming);
}

extern "C" void domain_tree_retain(address owner,address context,cfn<u32,address,address> keep) on cpu
    requires nonzero(keep) {
    retain_rows<1>(owner,context,keep);
}

extern "C" FactCursor domain_tree_cursor(address owner) on cpu {
    return row_cursor<1>(owner);
}

extern "C" address domain_tree_next(address owner,address cursor,u32 reverse) on cpu {
    return next_key<1>(owner,cursor,reverse);
}

extern "C" address domain_tree_merge(address left,address right,address left_cursor,address right_cursor,u32 operation) on cpu {
    return merge_keys<1>(left,right,left_cursor,right_cursor,operation);
}

extern "C" i32 domain_tree_compare(address left,address right) on cpu {
    return compare_trees<1>(left,right);
}
