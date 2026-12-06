module bootstrap.view_liveness_store;

address at(address data,u64 offset) on cpu {return unsafe_address(address_bits(data)+offset);}
bool same(Bytes a,Bytes b) on cpu {
    if(a.length!=b.length){return false;}
    u64 i=0u64;
    while(i<a.length){if(unsafe_position<u8>(at(a.data,i))!=unsafe_position<u8>(at(b.data,i))){return false;}i+=1u64;}
    return true;
}
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";
extern "C" i32 memcmp(address first,address second,u64 bytes) on cpu ensures memory(read) from "ucrtbase.dll";

struct PathHeader { u64 references; u64 length; u64 capacity; };
struct Location { Bytes name; address path; };
struct LiveRow { Location key; OrderedTree excluded; };
struct LiveCell { OrderedNode node; LiveRow row; };
struct PathCell { OrderedNode node; address path; };
struct PointRow { Span span; address before; address after; address invocation; };
struct PointCell { OrderedNode node; PointRow row; };
struct LiveState { OrderedTree points; address initial; address current; address outputs; };


OrderedTree empty_tree() on cpu { return OrderedTree(address(),0u64,0u64,0u64); }
address allocate(u64 bytes) on cpu {
    let data=HeapAlloc(GetProcessHeap(),0,bytes);
    if(data==address()){abort();}
    return data;
}
void free(address data) on cpu {
    if(data!=address()){HeapFree(GetProcessHeap(),0,data);}
}
address cell(OrderedTree tree,u64 stride,u64 index) on cpu {
    return at(tree.records,(index-1u64)*stride);
}
address payload(OrderedTree tree,u64 stride,u64 index) on cpu {
    return at(cell(tree,stride,index),size_of<OrderedNode>());
}

i32 order_integer(u64 left,u64 right) on cpu {
    return left<right ? i32(-1) : (left>right ? i32(1) : i32(0));
}
i32 order_bytes(Bytes left,Bytes right) on cpu {
    let length=min(left.length,right.length);
    if(length!=0u64){
        let order=memcmp(left.data,right.data,length);
        if(order!=i32(0)){return order;}
    }
    return order_integer(left.length,right.length);
}
PathView view_path(address path) on cpu {
    if(path==address()){return PathView(address(),0u64);}
    return PathView(at(path,size_of<PathHeader>()),unsafe_position<PathHeader>(path).length);
}
PathStep path_step(PathView path,u64 index) on cpu {
    return unsafe_position<PathStep>(at(path.steps,index*size_of<PathStep>()));
}
i32 order_step(PathStep left,PathStep right) on cpu {
    let kind=order_integer(u64(left.kind),u64(right.kind));
    if(kind!=i32(0)){return kind;}
    if(left.kind==0){return order_bytes(left.field,right.field);}
    let option=order_integer(u64(left.known),u64(right.known));
    return option!=i32(0) ? option : order_integer(u64(left.index),u64(right.index));
}
i32 order_paths(PathView left,PathView right) on cpu {
    let count=min(left.count,right.count);
    u64 index=0u64;
    while(index<count){
        let order=order_step(path_step(left,index),path_step(right,index));
        if(order!=i32(0)){return order;}
        index+=1u64;
    }
    return order_integer(left.count,right.count);
}
bool prefix(PathView first,PathView second) on cpu {
    if(first.count>second.count){return false;}
    return order_paths(first,PathView(second.steps,first.count))==i32(0);
}
extern "C" i32 compare_paths(address left,address right) on cpu {
    return order_paths(view_path(unsafe_position<address>(left)),view_path(unsafe_position<address>(right)));
}
extern "C" i32 compare_locations(address left,address right) on cpu {
    let a=unsafe_position<Location>(left);
    let b=unsafe_position<Location>(right);
    let name=order_bytes(a.name,b.name);
    return name!=i32(0) ? name : order_paths(view_path(a.path),view_path(b.path));
}
extern "C" i32 compare_points(address left,address right) on cpu {
    let a=unsafe_position<Span>(left);
    let b=unsafe_position<Span>(right);
    let start=order_integer(a.start,b.start);
    return start!=i32(0) ? start : order_integer(a.end,b.end);
}
extern "C" i32 compare_live_rows(address left,address right) on cpu {
    let order=compare_locations(left,right);
    if(order!=i32(0)){return order;}
    return ordered_tree_compare(address_of(unsafe_position<LiveRow>(left).excluded),
        address_of(unsafe_position<LiveRow>(right).excluded),size_of<PathCell>(),c_function(compare_paths));
}

void retain_path(address path) on cpu {
    if(path!=address()){unsafe_position<PathHeader>(path).references+=1u64;}
}
void release_path(address path) on cpu {
    if(path==address()){return;}
    let references=unsafe_position<PathHeader>(path).references-1u64;
    if(references==0u64){free(path);}
    else{unsafe_position<PathHeader>(path).references=references;}
}
address make_location(Bytes name) on cpu {
    let result=allocate(size_of<Location>());
    unsafe_position<Location>(result)=Location(name,address());
    return result;
}
void drop_location(address value) on cpu {
    release_path(unsafe_position<Location>(value).path);
    free(value);
}
void append_step(address value,PathStep step) on cpu {
    address path=unsafe_position<Location>(value).path;
    if(path==address()){
        path=allocate(size_of<PathHeader>()+size_of<PathStep>());
        unsafe_position<PathHeader>(path)=PathHeader(1u64,0u64,1u64);
        unsafe_position<Location>(value).path=path;
    }
    let length=unsafe_position<PathHeader>(path).length;
    let capacity=unsafe_position<PathHeader>(path).capacity;
    if(length==capacity){
        let grown=HeapReAlloc(GetProcessHeap(),0,path,size_of<PathHeader>()+capacity*2u64*size_of<PathStep>());
        if(grown==address()){abort();}
        path=grown;
        unsafe_position<Location>(value).path=path;
        unsafe_position<PathHeader>(path).capacity=capacity*2u64;
    }
    unsafe_position<PathStep>(at(path,size_of<PathHeader>()+length*size_of<PathStep>()))=step;
    unsafe_position<PathHeader>(path).length=length+1u64;
}
void append_field(address value,Bytes field) on cpu {
    append_step(value,PathStep(field,0,0,0));
}
void append_index(address value,Optional<u32> index) on cpu {
    append_step(value,PathStep(Bytes(address(),0u64),1,index.present,index.present!=0 ? index.value : 0));
}

void release_excluded(OrderedTree tree) on cpu {
    u64 index=1u64;
    while(index<=tree.count){
        release_path(unsafe_position<address>(payload(tree,size_of<PathCell>(),index)));
        index+=1u64;
    }
    free(tree.records);
}
OrderedTree clone_excluded(address source) on cpu {
    OrderedTree result=empty_tree();
    ordered_tree_copy(source,address_of(result),size_of<PathCell>());
    u64 index=1u64;
    while(index<=result.count){
        retain_path(unsafe_position<address>(payload(result,size_of<PathCell>(),index)));
        index+=1u64;
    }
    return result;
}
void insert_path(address tree,address path) on cpu {
    let place=ordered_tree_seek(tree,size_of<PathCell>(),address_of(path),c_function(compare_paths));
    if(place.entry==address()){
        retain_path(path);
        let entry=ordered_tree_insert_slot(tree,size_of<PathCell>(),place.parent,place.order);
        unsafe_position<address>(entry)=path;
    }
}
address fresh() on cpu {
    let live=allocate(size_of<OrderedTree>());
    unsafe_position<OrderedTree>(live)=empty_tree();
    return live;
}
void drop_live_row(LiveRow row) on cpu {
    release_path(row.key.path);
    release_excluded(row.excluded);
}
void release_live_set(address live) on cpu {
    if(live==address()){return;}
    let tree=unsafe_position<OrderedTree>(live);
    u64 index=1u64;
    while(index<=tree.count){
        drop_live_row(unsafe_position<LiveRow>(payload(tree,size_of<LiveCell>(),index)));
        index+=1u64;
    }
    free(tree.records);
    free(live);
}
void clone_live_entry(address source,address target) on cpu {
    let key=unsafe_position<LiveRow>(source).key;
    retain_path(key.path);
    let set=clone_excluded(address_of(unsafe_position<LiveRow>(source).excluded));
    unsafe_position<LiveRow>(target)=LiveRow(key,set);
}
address copy(address live) on cpu {
    let result=fresh();
    ordered_tree_copy(live,result,size_of<LiveCell>());
    let tree=unsafe_position<OrderedTree>(result);
    u64 index=1u64;
    while(index<=tree.count){
        let entry=payload(tree,size_of<LiveCell>(),index);
        retain_path(unsafe_position<LiveRow>(entry).key.path);
        let excluded=clone_excluded(address_of(unsafe_position<LiveRow>(entry).excluded));
        unsafe_position<LiveRow>(entry).excluded=excluded;
        index+=1u64;
    }
    return result;
}
bool equal(address left,address right) on cpu {
    return ordered_tree_compare(left,right,size_of<LiveCell>(),c_function(compare_live_rows))==i32(0);
}
void read_place(address live,address value) on cpu {
    let place=ordered_tree_seek(live,size_of<LiveCell>(),value,c_function(compare_locations));
    if(place.entry==address()){
        let entry=ordered_tree_insert_slot(live,size_of<LiveCell>(),place.parent,place.order);
        unsafe_position<LiveRow>(entry)=LiveRow(unsafe_position<Location>(value),empty_tree());
        free(value);
        return;
    }
    release_excluded(unsafe_position<LiveRow>(place.entry).excluded);
    unsafe_position<LiveRow>(place.entry).excluded=empty_tree();
    drop_location(value);
}
OrderedTree common_exclusions(OrderedTree left,OrderedTree right) on cpu {
    OrderedTree result=empty_tree();
    u64 a=1u64;
    while(a<=left.count){
        let ap=unsafe_position<address>(payload(left,size_of<PathCell>(),a));
        let av=view_path(ap);
        u64 b=1u64;
        while(b<=right.count){
            let bp=unsafe_position<address>(payload(right,size_of<PathCell>(),b));
            let bv=view_path(bp);
            if(prefix(av,bv)){insert_path(address_of(result),bp);}
            else if(prefix(bv,av)){insert_path(address_of(result),ap);}
            b+=1u64;
        }
        a+=1u64;
    }
    return result;
}
void unite(address live,address other) on cpu {
    let tree=unsafe_position<OrderedTree>(other);
    u64 index=1u64;
    while(index<=tree.count){
        let incoming=payload(tree,size_of<LiveCell>(),index);
        let place=ordered_tree_seek(live,size_of<LiveCell>(),incoming,c_function(compare_locations));
        if(place.entry==address()){
            let entry=ordered_tree_insert_slot(live,size_of<LiveCell>(),place.parent,place.order);
            clone_live_entry(incoming,entry);
        }else{
            let current=unsafe_position<LiveRow>(place.entry).excluded;
            let common=common_exclusions(current,unsafe_position<LiveRow>(incoming).excluded);
            release_excluded(current);
            unsafe_position<LiveRow>(place.entry).excluded=common;
        }
        index+=1u64;
    }
}
struct Written { Location key; u32 name_only; };
extern "C" u32 retain_live(address context,address entry) on cpu {
    let write=unsafe_position<Written>(context);
    let row=unsafe_position<LiveRow>(entry);
    if(order_bytes(row.key.name,write.key.name)!=i32(0)){return 1;}
    let written=view_path(write.key.path);
    let current=view_path(row.key.path);
    if(write.name_only!=0 || prefix(written,current)){
        drop_live_row(row);
        return 0;
    }
    if(prefix(current,written)){
        insert_path(address_of(unsafe_position<LiveRow>(entry).excluded),write.key.path);
    }
    return 1;
}
void kill(address live,address written) on cpu {
    let key=unsafe_position<Location>(written);
    let view=view_path(key.path);
    u64 index=0u64;
    while(index<view.count){
        let step=path_step(view,index);
        if(step.kind==1 && step.known==0){return;}
        index+=1u64;
    }
    let write=Written(key,0);
    ordered_tree_retain_owned(live,size_of<LiveCell>(),address_of(write),c_function(retain_live));
}
void kill_name(address live,Bytes name) on cpu {
    let write=Written(Location(name,address()),1);
    ordered_tree_retain_owned(live,size_of<LiveCell>(),address_of(write),c_function(retain_live));
}

address points(address state) on cpu { return address_of(unsafe_position<LiveState>(state).points); }
OrderedPlace find_point(address state,Span span) on cpu {
    return ordered_tree_seek(points(state),size_of<PointCell>(),address_of(span),c_function(compare_points));
}
void put_point(address state,Span span,address before,address after,address invocation) on cpu {
    let place=find_point(state,span);
    if(place.entry==address()){
        let entry=ordered_tree_insert_slot(points(state),size_of<PointCell>(),place.parent,place.order);
        unsafe_position<PointRow>(entry)=PointRow(span,before,after,invocation);
        return;
    }
    let previous=unsafe_position<PointRow>(place.entry);
    release_live_set(previous.before);
    release_live_set(previous.after);
    // A plain statement/expression update only replaces its before/after sets.
    if(invocation!=address()){release_live_set(previous.invocation);}
    let retained=invocation==address() ? previous.invocation : invocation;
    unsafe_position<PointRow>(place.entry)=PointRow(span,before,after,retained);
}
extern "C" void release_state(address state) on cpu {
    let owner=unsafe_position<LiveState>(state);
    let tree=owner.points;
    u64 index=1u64;
    while(index<=tree.count){
        let point=unsafe_position<PointRow>(payload(tree,size_of<PointCell>(),index));
        release_live_set(point.before);
        release_live_set(point.after);
        release_live_set(point.invocation);
        index+=1u64;
    }
    free(tree.records);
    release_live_set(owner.initial);
    release_live_set(owner.outputs);
    free(state);
}
extern "C" void select_point(address state,Span span,Selection selection) on cpu {
    if(selection==Selection::Return){
        unsafe_position<LiveState>(state).current=unsafe_position<LiveState>(state).outputs;
        return;
    }
    let place=find_point(state,span);
    if(place.entry==address()){return;}
    let row=unsafe_position<PointRow>(place.entry);
    let live=selection==Selection::Before ? row.before : (selection==Selection::After ? row.after : row.invocation);
    if(live!=address()){unsafe_position<LiveState>(state).current=live;}
}
extern "C" UseCursor seek_use(address state,Bytes name) on cpu {
    let live=unsafe_position<LiveState>(state).current;
    let tree=unsafe_position<OrderedTree>(live);
    u64 index=tree.root;
    u64 found=0u64;
    while(index!=0u64){
        let row=cell(tree,size_of<LiveCell>(),index);
        let node=unsafe_position<OrderedNode>(row);
        let key=unsafe_position<LiveRow>(at(row,size_of<OrderedNode>())).key;
        if(order_bytes(key.name,name)>=i32(0)){found=index;index=node.left;}
        else{index=node.right;}
    }
    return UseCursor(live,found);
}
extern "C" UseRow read_use(UseCursor cursor,Bytes name) on cpu {
    let absent=UseRow(PathView(address(),0u64),address(),0u64,0);
    if(cursor.next==0u64){return absent;}
    let tree=unsafe_position<OrderedTree>(cursor.live);
    let entry=payload(tree,size_of<LiveCell>(),cursor.next);
    let key=unsafe_position<LiveRow>(entry).key;
    if(order_bytes(key.name,name)!=i32(0)){return absent;}
    return UseRow(view_path(key.path),address_of(unsafe_position<LiveRow>(entry).excluded),
        ordered_tree_next(tree,size_of<LiveCell>(),cursor.next),1);
}
bool component_in_path(address type_owner,PathView path,u64 component,ComponentProjection host) on cpu
    requires nonzero(host.shape) requires nonzero(host.field) {
    address owner=type_owner;
    u64 position=component;
    u64 index=0u64;
    while(true){
        let shape=host.shape(owner);
        if(position>=shape.width){return false;}
        if(index==path.count||shape.view!=0){return true;}
        let step=path_step(path,index);
        if(step.kind==0){
            address child=address();
            u64 ordinal=0u64;
            while(ordinal<shape.fields){
                let field=host.field(owner,ordinal);
                if(same(field.name,step.field)){
                    if(position<field.first){return false;}
                    position-=field.first;
                    child=field.type_owner;
                    break;
                }
                ordinal+=1u64;
            }
            if(child==address()){return false;}
            owner=child;
        }else{
            if(shape.element==address()){return false;}
            let width=host.shape(shape.element).width;
            if(width==0u64){return false;}
            if(step.known!=0&&position/width!=u64(step.index)){return false;}
            position=position%width;
            owner=shape.element;
        }
        index+=1u64;
    }
}

bool matches_path_prefix(PathView path,address path_prefix) on cpu {
    address current=path_prefix;
    while(current!=address()){
        let part=unsafe_position<PathPrefix>(current);
        if(order_step(path_step(path,part.length-1u64),part.step)!=i32(0)){return false;}
        current=part.prior;
    }
    return true;
}

extern "C" bool selected_view_component(address type_owner,PathView path,address excluded,address path_prefix,
    u64 component,ComponentProjection host) on cpu
    requires nonzero(host.shape) requires nonzero(host.field) {
    if(!component_in_path(type_owner,path,component,host)){return false;}
    if(excluded==address()){return true;}

    let length=path_prefix==address()?0u64:unsafe_position<PathPrefix>(path_prefix).length;
    let tree=unsafe_position<OrderedTree>(excluded);
    u64 index=ordered_tree_first(tree,size_of<PathCell>());
    while(index!=0u64){
        let original=view_path(unsafe_position<address>(payload(tree,size_of<PathCell>(),index)));
        if(length<=original.count&&matches_path_prefix(original,path_prefix)){
            let suffix=PathView(at(original.steps,length*size_of<PathStep>()),original.count-length);
            if(component_in_path(type_owner,suffix,component,host)){return false;}
        }
        index=ordered_tree_next(tree,size_of<PathCell>(),index);
    }
    return true;
}


PathStep no_step() on cpu { return PathStep(Bytes(address(),0u64),0,0,0); }

PathView stored_suffix(PathView path) on cpu {
    return PathView(at(path.steps,size_of<PathStep>()),path.count-1u64);
}

extern "C" StoredRange stored_range(address owner,PathView path,usize count,ComponentProjection host) on cpu
    requires nonzero(host.shape) requires nonzero(host.field) {
    if (path.count == 0u64) { return StoredRange(0u64,count,path); }
    let step = path_step(path,0u64);
    let suffix = stored_suffix(path);
    let shape = host.shape(owner);
    if (step.kind == 0) {
        usize end = shape.fields < count ? shape.fields : count;
        usize index = 0u64;
        while (index < end) {
            if (same(host.field(owner,index).name,step.field)) { return StoredRange(index,index+1u64,suffix); }
            index = index + 1u64;
        }
        return StoredRange(0u64,0u64,suffix);
    }
    if (shape.element == address()) { return StoredRange(0u64,0u64,suffix); }
    usize end = shape.elements < count ? shape.elements : count;
    if (step.known == 0) { return StoredRange(0u64,end,suffix); }
    usize selected = usize(step.index);
    return selected < end ? StoredRange(selected,selected+1u64,suffix) : StoredRange(0u64,0u64,suffix);
}

extern "C" StoredChild stored_child(StoredLayout layout,PathView path,usize index) on cpu {
    if (path.count != 0u64) { return StoredChild(layout.ty,path_step(path,0u64),layout.offset,1); }
    if (layout.kind == 2) { return StoredChild(layout.ty,no_step(),layout.offset,0); }
    let step = layout.kind == 1 ? PathStep(Bytes(address(),0u64),1,1,u32(index)) :
        PathStep(layout.name,0,0,0);
    return StoredChild(layout.ty,step,layout.offset,1);
}

extern "C" StoredIndex stored_index(PathView path) on cpu {
    if (path.count == 0u64) { return StoredIndex(path,no_step(),0,1); }
    let step = path_step(path,0u64);
    return StoredIndex(stored_suffix(path),step,u32(step.kind == 1),0);
}

extern "C" TransferDepth transfer_depth(address context,usize count,u32 word,
    cfn<TransferWords,address,usize> ensures memory(read) transfer) on cpu requires nonzero(transfer) {
    TransferDepth result = TransferDepth(0u64,0);
    usize index = 0u64;
    while (index < count) {
        let entry = transfer(context,index);
        if (entry.depth != 0u64) {
            if (entry.depth > result.depth) { result.depth = entry.depth; }
            result.present = 1;
        } else {
            usize ordinal = 0u64;
            while (ordinal < entry.count) {
                if (unsafe_position<u32>(at(entry.words,ordinal*4u64)) == word) { result.present = 1; break; }
                ordinal = ordinal + 1u64;
            }
        }
        index = index + 1u64;
    }
    return result;
}

extern "C" void transfer_components(address parent,usize width,address child,usize count,u32 offset,
    address context,ComponentTransfer host) on cpu requires nonzero(host.word) requires nonzero(host.retain) {
    usize index = 0u64;
    while (index < count) {
        let word = offset + host.word(child,index);
        usize root = 0u64;
        while (root < width) {
            if (host.word(parent,root) == word) { host.retain(context,root,index); break; }
            root = root + 1u64;
        }
        index = index + 1u64;
    }
}

address create_liveness_state() on cpu {
    address state=allocate(size_of<LiveState>());
    unsafe_position<LiveState>(state).points=empty_tree();
    return state;
}

void publish_liveness_state(address state,address initial,address outputs) on cpu {
    unsafe_position<LiveState>(state).initial=initial;
    unsafe_position<LiveState>(state).current=initial;
    unsafe_position<LiveState>(state).outputs=outputs;
}
