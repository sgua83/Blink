module bootstrap.ownership_path;
import blink.windows.native_rows;
import bootstrap.type_layout;
import bootstrap.ownership_position;

// The native Ownership value starts with its shared C u32 discriminant.
u32 ownership_kind(address value) on cpu {return unsafe_position<u32>(value);}

extern "C" u32 ownership(address value,u32 truth) on cpu {
    let kind=ownership_kind(value);
    if(kind==3 && truth!=2){return truth!=0 ? 1 : 0;}
    return kind;
}

extern "C" u32 possible(u32 truth) on cpu {return truth!=0 ? 1 : 0;}

struct ResidencySelectedLayout { u32 tag; u32 pad; address condition; address yes; address no; };
struct PathResidencyFrame { u32 stage; address a; address b; address c; address d; };
struct PathResidencyStack { address data; u64 len; u64 cap; };

void push_path_residency(inout PathResidencyStack stack, PathResidencyFrame frame) on cpu {
    if (stack.len + 1u64 > stack.cap) {
        stack.cap = stack.cap * 2u64;
        stack.data = realloc_bytes(stack.data, stack.cap * size_of<PathResidencyFrame>());
    }
    unsafe_position<PathResidencyFrame>(unsafe_address(address_bits(stack.data) + stack.len * size_of<PathResidencyFrame>())) = frame;
    stack.len += 1u64;
}

extern "C" void resolve_path_residency(address context,address value,address output,usize residency_size,
    cfn<u32,address,address> truth,
    cfn<void,address,address> copy,
    cfn<void,address,address,address,address> finish_choice) on cpu
    requires nonzero(truth) requires nonzero(copy) requires nonzero(finish_choice) {
    PathResidencyStack stack=PathResidencyStack(alloc_bytes(8u64*size_of<PathResidencyFrame>()),1u64,8u64);
    unsafe_position<PathResidencyFrame>(stack.data)=PathResidencyFrame(0,value,output,address(),address());
    while(stack.len!=0u64){
        stack.len-=1u64;
        PathResidencyFrame cur=unsafe_position<PathResidencyFrame>(unsafe_address(address_bits(stack.data)+stack.len*size_of<PathResidencyFrame>()));
        if(cur.stage==1){
            finish_choice(cur.a,cur.b,cur.c,cur.d);
            free_bytes(cur.c);
            free_bytes(cur.b);
        }else{
            address node=cur.a;
            while(true){
                let selected=unsafe_position<ResidencySelectedLayout>(node);
                if(selected.tag!=2){
                    copy(node,cur.b);
                    break;
                }
                let result=truth(context,selected.condition);
                if(result==2){
                    let yes_buf=alloc_bytes(residency_size);
                    let no_buf=alloc_bytes(residency_size);
                    zero_bytes(yes_buf,residency_size);
                    zero_bytes(no_buf,residency_size);
                    push_path_residency(stack,PathResidencyFrame(1,selected.condition,yes_buf,no_buf,cur.b));
                    push_path_residency(stack,PathResidencyFrame(0,selected.no,no_buf,address(),address()));
                    push_path_residency(stack,PathResidencyFrame(0,selected.yes,yes_buf,address(),address()));
                    break;
                }
                node=result==1 ? selected.yes : selected.no;
            }
        }
    }
    free_bytes(stack.data);
}

void push_path_address(inout Rows rows, address item) on cpu {
    if (!reserve_one(rows, size_of<address>())) { abort_memory(); }
    unsafe_position<address>(unsafe_address(address_bits(rows.data) + rows.count * size_of<address>())) = item;
    rows.count += 1u64;
}

extern "C" void resolve_path_model(address context,address value,
    cfn<usize,address,address> refine,
    cfn<address,address,usize> child) on cpu
    requires nonzero(refine) requires nonzero(child) {
    Rows stack = empty_rows();
    push_path_address(stack, value);
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        usize children = refine(context, cur);
        usize rem = children;
        while (rem > 0u64) {
            rem -= 1u64;
            let next = child(cur, rem);
            if (next != address()) { push_path_address(stack, next); }
        }
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}

u32 metadata_available(address context,address ownership_value,u32 resolved,PathMetadataHost host) on cpu
    requires nonzero(host.resolved_kind) {
    let kind=resolved!=0 ? host.resolved_kind(context,ownership_value) : ownership_kind(ownership_value);
    return kind==1 || kind==2 ? 1 : 0;
}

extern "C" void update_path_metadata(address context,PathMetadata value,address declared,address inherited,
    u32 is_field,u32 forget,u32 resolved,PathMetadataHost host) on cpu
    requires nonzero(host.fields.types.inspect) requires nonzero(host.fields.types.child)
    requires nonzero(host.fields.part) requires nonzero(host.child) requires nonzero(host.resolved_kind) requires nonzero(host.apply) requires nonzero(host.project) {
    if(value.kind==PathModelKind::Other){return;}
    address place=value.place;
    if(value.kind==PathModelKind::Dataset){
        if(inherited!=address()){place=inherited;}
        if(forget==0 && metadata_available(context,value.ownership,resolved,host)==0){return;}
        if(place!=address()){host.apply(context,place,forget);}
        return;
    }
    if(is_field!=0){place=inherited;}
    let ty=declared!=address() ? declared : value.ty;
    let shape=host.fields.types.inspect(ty);
    if(shape.variants!=0u64 || shape.cleanup!=0 || shape.task!=0){
        if(forget==0 && metadata_available(context,value.ownership,resolved,host)==0){return;}
        if(place!=address()){host.apply(context,place,forget);}
        return;
    }
    let fields=shape.array!=0 ? u64(shape.count) : shape.fields;
    usize index=0u64;
    while(index<fields){
        let field=host.fields.part(ty,index);
        if(contains(field.value,Property::Resources,host.fields.types)!=0){
            let child=host.child(value.node,index);
            if(place==address()){
                update_path_metadata(context,child,field.value,address(),1,forget,resolved,host);
            }else{
                host.project(context,ty,place,field.value,field.offset,child,forget,resolved);
            }
        }
        index+=1u64;
    }
}

extern "C" u32 path_overlaps(address changed,address value,PositionView positions,cfn<u32,address,address> contains) on cpu
    requires nonzero(contains) {
    Rows stack = empty_rows();
    push_path_address(stack, value);
    u32 found = 0;
    while (stack.count > 0u64) {
        stack.count -= 1u64;
        address cur = unsafe_position<address>(unsafe_address(address_bits(stack.data) + stack.count * size_of<address>()));
        if (contains(changed, cur) != 0) { found = 1; break; }
        let node = inspect_position(cur, positions);
        if (node.kind == 10) {
            usize rem = node.count;
            while (rem > 0u64) {
                rem -= 1u64;
                push_path_address(stack, position_child(cur, rem, positions));
            }
        }
    }
    if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
    return found;
}

address residency_work_slot(address work,u64 index) on cpu {
    return unsafe_address(address_bits(work)+index*size_of<ResidencyContractWork>());
}

extern "C" void walk_residency_contracts(address context,
    cfn<ResidencyContractWork,address> root,
    cfn<void,address,ResidencyContractWork> begin,
    cfn<u32,address,address,address> next) on cpu
    requires nonzero(root) requires nonzero(begin) requires nonzero(next) {
    address work=address();
    u64 capacity=0u64;
    u64 count=0u64;
    ResidencyContractWork current=root(context);
    while(address_bits(current.name.bytes)!=0u64){
        begin(context,current);
        ResidencyContractWork loaded=ResidencyContractWork(NameBytes(address(),0u64),address());
        u32 state=next(context,current.provider,address_of(loaded));
        while(state==1 || state==2){
            if(state==2){
                if(count==capacity){
                    u64 grown=max(4u64,capacity*2u64);
                    usize bytes=grown*size_of<ResidencyContractWork>();
                    work=realloc_bytes(work,bytes);
                    capacity=grown;
                }
                unsafe_position<ResidencyContractWork>(residency_work_slot(work,count))=loaded;
                count+=1u64;
            }
            state=next(context,current.provider,address_of(loaded));
        }
        if(state==3){break;}
        if(count==0u64){
            current=root(context);
        }else{
            count-=1u64;
            current=unsafe_position<ResidencyContractWork>(residency_work_slot(work,count));
        }
    }
    free_bytes(work);
}

struct ResourceOutputSegment { address parent; address fields; usize count; };
struct ResourceOutputBuffer {
    address rows;
    usize count;
    usize capacity;
};
struct ReturnPaths { address words; usize count; usize capacity; };

address return_path_word(address words, usize index) on cpu {
    return unsafe_address(address_bits(words) + index * size_of<usize>());
}

struct OwnedResourceOutputPath { u64 strong; usize depth; };

address resource_path_offsets(address path) on cpu {
    return unsafe_address(address_bits(path)+size_of<OwnedResourceOutputPath>());
}

extern "C" address own_resource_output_path(address tail,usize depth) on cpu {
    if(depth==0u64){return address();}
    let limit=9223372036854775807u64/size_of<usize>();
    let header=size_of<OwnedResourceOutputPath>()/size_of<usize>();
    if(depth>=limit-header){abort_memory();}
    let prefix=header+depth+1u64;
    address cursor=tail;
    usize words=0u64;
    while(cursor!=address()){
        let part=unsafe_position<ResourceOutputSegment>(cursor);
        if(part.count>limit-prefix-words){abort_memory();}
        words+=part.count;
        cursor=part.parent;
    }
    let path=alloc_bytes((prefix+words)*size_of<usize>());
    unsafe_position<OwnedResourceOutputPath>(path)=OwnedResourceOutputPath(1u64,depth);
    let offsets=resource_path_offsets(path);
    let records=return_path_word(path,prefix);
    unsafe_position<usize>(return_path_word(offsets,depth))=words;
    cursor=tail;
    usize index=depth;
    while(cursor!=address()){
        let part=unsafe_position<ResourceOutputSegment>(cursor);
        words-=part.count;
        index-=1u64;
        unsafe_position<usize>(return_path_word(offsets,index))=words;
        if(part.count!=0u64){copy_bytes(return_path_word(records,words),part.fields,part.count*size_of<usize>());}
        cursor=part.parent;
    }
    return path;
}

extern "C" void retain_resource_output_path(address path) on cpu {
    if(path==address()){return;}
    let previous=atomic_add(unsafe_position<atomic<u64>>(path),1u64,relaxed);
    if(previous>9223372036854775807u64){abort_memory();}
}

extern "C" void release_resource_output_path(address path) on cpu {
    if(path!=address()&&atomic_sub(unsafe_position<atomic<u64>>(path),1u64,acq_rel)==1u64){
        free_bytes(path);
    }
}

extern "C" usize resource_output_depth(address path) on cpu {
    return path==address() ? 0u64 : unsafe_position<OwnedResourceOutputPath>(path).depth;
}

extern "C" BorrowResourceFields resource_output_fields(address path,usize index) on cpu {
    let depth=resource_output_depth(path);
    if(index>=depth){return BorrowResourceFields(address(),0u64);}
    let offsets=resource_path_offsets(path);
    let start=unsafe_position<usize>(return_path_word(offsets,index));
    let end=unsafe_position<usize>(return_path_word(offsets,index+1u64));
    return BorrowResourceFields(return_path_word(offsets,depth+1u64+start),end-start);
}

i32 order_resource_number(usize a,usize b) on cpu {
    return a==b ? i32(0) : a<b ? i32(-1) : i32(1);
}

i32 order_resource_fields(BorrowResourceFields a,BorrowResourceFields b) on cpu {
    let shared=min(a.count,b.count);
    usize index=0u64;
    while(index<shared){
        let order=order_resource_number(unsafe_position<usize>(return_path_word(a.fields,index)),
            unsafe_position<usize>(return_path_word(b.fields,index)));
        if(order!=0){return order;}
        index+=1u64;
    }
    return order_resource_number(a.count,b.count);
}

extern "C" i32 compare_resource_output_key(address left,address right) on cpu {
    let a=unsafe_position<BorrowResourceKey>(left);
    let b=unsafe_position<BorrowResourceKey>(right);
    let root=order_resource_number(a.root,b.root);
    if(root!=0 || a.path==b.path){return root;}
    let count_a=resource_output_depth(a.path);
    let count_b=resource_output_depth(b.path);
    let shared=min(count_a,count_b);
    usize index=0u64;
    while(index<shared){
        let order=order_resource_fields(resource_output_fields(a.path,index),resource_output_fields(b.path,index));
        if(order!=0){return order;}
        index+=1u64;
    }
    return order_resource_number(count_a,count_b);
}

address borrow_model_resource(address model) on cpu {
    return return_path_word(model,1u64);
}

extern "C" i32 compare_borrow_model_output(address left,address right) on cpu {
    let a=unsafe_position<BorrowModelOutputKind>(left);
    let b=unsafe_position<BorrowModelOutputKind>(right);
    if(a!=b){return order_resource_number(u64(u32(a)),u64(u32(b)));}
    if(a==BorrowModelOutputKind::Value){
        return order_resource_number(unsafe_position<BorrowModelValueKey>(left).component,
            unsafe_position<BorrowModelValueKey>(right).component);
    }
    let order=compare_resource_output_key(borrow_model_resource(left),borrow_model_resource(right));
    if(order!=0 || a!=BorrowModelOutputKind::Element){return order;}
    return order_resource_number(unsafe_position<BorrowModelElementKey>(left).component,
        unsafe_position<BorrowModelElementKey>(right).component);
}

address borrow_output_model(address output,BorrowOutputKind kind) on cpu {
    return return_path_word(output,kind==BorrowOutputKind::Returned ? 1u64 : 2u64);
}

extern "C" i32 compare_borrow_output(address left,address right) on cpu {
    let a=unsafe_position<BorrowOutputKind>(left);
    let b=unsafe_position<BorrowOutputKind>(right);
    if(a!=b){return order_resource_number(u64(u32(a)),u64(u32(b)));}
    if(a==BorrowOutputKind::Written){
        let order=order_resource_number(unsafe_position<usize>(return_path_word(left,1u64)),
            unsafe_position<usize>(return_path_word(right,1u64)));
        if(order!=0){return order;}
    }
    return compare_borrow_model_output(borrow_output_model(left,a),borrow_output_model(right,b));
}

extern "C" i32 compare_borrow_call_result(address left,address right) on cpu {
    let order=order_resource_number(unsafe_position<usize>(left),unsafe_position<usize>(right));
    return order==0 ? compare_borrow_output(return_path_word(left,1u64),return_path_word(right,1u64)) : order;
}

address borrow_call_resource_path(address owner) on cpu {
    let output=return_path_word(owner,1u64);
    let model=borrow_output_model(output,unsafe_position<BorrowOutputKind>(output));
    return unsafe_position<BorrowModelOutputKind>(model)==BorrowModelOutputKind::Value
        ? address() : unsafe_position<BorrowResourceKey>(borrow_model_resource(model)).path;
}

extern "C" void clone_borrow_call_result(address source,address output) on cpu {
    retain_resource_output_path(borrow_call_resource_path(source));
    move_borrow_call_result(source,output);
}

extern "C" void move_borrow_call_result(address source,address output) on cpu {
    copy_bytes(output,source,size_of<BorrowCallOutputStorage>());
}

extern "C" void release_borrow_call_result(address owner) on cpu {
    release_resource_output_path(borrow_call_resource_path(owner));
}

extern "C" void collect_return_path(address context, address fields, usize count) on cpu {
    ReturnPaths paths = unsafe_position<ReturnPaths>(context);
    usize end = paths.count + count + 1u64;
    if (end > paths.capacity) {
        paths.capacity = max(end, max(paths.capacity * 2u64, 4u64));
        usize bytes = paths.capacity * size_of<usize>();
        paths.words = realloc_bytes(paths.words, bytes);
    }
    unsafe_position<usize>(return_path_word(paths.words, paths.count)) = count;
    usize index = 0u64;
    while (index < count) {
        unsafe_position<usize>(return_path_word(paths.words, paths.count + 1u64 + index)) =
            unsafe_position<usize>(return_path_word(fields, index));
        index += 1u64;
    }
    paths.count = end;
    unsafe_position<ReturnPaths>(context) = paths;
}

ReturnPaths return_paths(address ty, TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) {
    ReturnPaths paths = ReturnPaths(address(), 0u64, 0u64);
    dataset_paths(ty, host, address_of(paths), c_function(collect_return_path));
    return paths;
}

void push_return_resource(inout ResourceOutputBuffer out, usize ordinal,
        address tail, usize depth, address root, address data) on cpu {
    if (out.count == out.capacity) {
        usize next_cap = out.capacity == 0u64 ? 8u64 : out.capacity * 2u64;
        u64 bytes = u64(next_cap) * size_of<ReturnResourceRow>();
        out.rows = out.rows == address() ? alloc_bytes(bytes) : realloc_bytes(out.rows, bytes);
        out.capacity = next_cap;
    }
    address owned_path = own_resource_output_path(tail, depth);
    address slot = unsafe_address(address_bits(out.rows) + out.count * size_of<ReturnResourceRow>());
    unsafe_position<ReturnResourceRow>(slot) = ReturnResourceRow(ordinal, owned_path, root, data);
    out.count += 1u64;
}

void walk_return_children(inout ResourceOutputBuffer out, ResourceOutputHost host, u32 borrow,
        address root, usize ordinal, address parent, address path, usize depth, bool parent_available) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.select) requires nonzero(host.element)
    requires nonzero(host.nonempty) {
    ResourceOutputElement element = host.element(parent);
    if (element.model == address()) { return; }

    ReturnPaths paths = return_paths(element.ty, host.types);
    bool available = parent_available;
    bool check_parent = available && borrow != 0;
    usize cursor = 0u64;
    while (cursor < paths.count) {
        usize count = unsafe_position<usize>(return_path_word(paths.words, cursor));
        address fields = return_path_word(paths.words, cursor + 1u64);
        cursor += count + 1u64;
        address child = host.select(element.model, fields, count);
        if (child != address()) {
            if (check_parent) {
                available = host.nonempty(parent) != 0;
                check_parent = false;
            }
            ResourceOutputSegment part = ResourceOutputSegment(path, fields, count);
            address data = available ? child : address();
            push_return_resource(out, ordinal, address_of(part), depth + 1u64, root, data);
            walk_return_children(out, host, borrow, root, ordinal, child, address_of(part), depth + 1u64, available);
        }
    }
    free_bytes(paths.words);
}

extern "C" ReturnResourceList collect_return_resources(ResourceOutputSource source, u32 borrow,
        ResourceOutputHost host) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.select) requires nonzero(host.element)
    requires nonzero(host.nonempty) {
    ResourceOutputBuffer out = ResourceOutputBuffer(address(), 0u64, 0u64);
    if (source.ty == address()) {
        push_return_resource(out, 0u64, address(), 0u64, source.model, source.model);
        walk_return_children(out, host, borrow, source.model, 0u64, source.model, address(), 0u64, true);
        return ReturnResourceList(out.rows, out.count);
    }

    ReturnPaths paths = return_paths(source.ty, host.types);
    usize cursor = 0u64;
    usize roots = 0u64;
    // Emit every root before its descendants. Reuse each consumed path row's space for its slot.
    while (cursor < paths.count) {
        usize count = unsafe_position<usize>(return_path_word(paths.words, cursor));
        address fields = return_path_word(paths.words, cursor + 1u64);
        cursor += count + 1u64;
        address data = host.select(source.model, fields, count);
        unsafe_position<address>(return_path_word(paths.words, roots)) = data;
        push_return_resource(out, roots, address(), 0u64, data, data);
        roots += 1u64;
    }
    usize ordinal = 0u64;
    while (ordinal < roots) {
        address data = unsafe_position<address>(return_path_word(paths.words, ordinal));
        if (data != address()) {
            walk_return_children(out, host, borrow, data, ordinal, data, address(), 0u64, true);
        }
        ordinal += 1u64;
    }
    free_bytes(paths.words);
    return ReturnResourceList(out.rows, out.count);
}

extern "C" void drop_return_resources(ReturnResourceList list) on cpu {
    usize i = 0u64;
    while (i < list.count) {
        address slot = unsafe_address(address_bits(list.rows) + i * size_of<ReturnResourceRow>());
        release_resource_output_path(unsafe_position<ReturnResourceRow>(slot).path);
        i += 1u64;
    }
    if (list.rows != address()) { free_bytes(list.rows); }
}

