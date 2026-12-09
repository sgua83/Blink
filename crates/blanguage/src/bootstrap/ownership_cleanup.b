module bootstrap.ownership_cleanup;
import blink.windows.native_rows;

enum WalkRole:u32 { Owner=0; Children=1; Data=2; Awaiting=3; FinishData=4; };
struct WalkFrame {
    address parent;
    address node;
    address output;
    address nested;
    usize index;
    usize count;
    WalkRole role;
    bool conditional;
};

address push_frame(address parent,address node,address output,usize count,WalkRole role,bool conditional,
    CleanupHost host) on cpu requires nonzero(host.initialize) {
    bool owns_borrow = role != WalkRole::Children;
    usize bytes = size_of<WalkFrame>();
    if (owns_borrow) { bytes += host.borrow_size + host.borrow_align - 1u64; }
    address storage = alloc_bytes(bytes);
    address nested = address();
    if (owns_borrow) {
        usize mask = host.borrow_align - 1u64;
        nested = unsafe_address((address_bits(storage) + size_of<WalkFrame>() + mask) & ~mask);
        host.initialize(nested);
    }
    unsafe_position<WalkFrame>(storage) = WalkFrame(parent,node,output,nested,0u64,count,role,conditional);
    return storage;
}

address push_subject(address parent,Item subject,address output,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data_maximum)
    requires nonzero(host.owner_views) requires nonzero(host.initialize) {
    if (subject.kind == 4) {
        let info = host.owner(subject.node);
        if ((info.flags & 1) == 0) { return parent; }
        host.owner_views(subject.node,output,info);
        if (info.count == 0u64) { return parent; }
        return push_frame(parent,subject.node,output,info.count,WalkRole::Owner,(info.flags & 2) != 0,host);
    }
    if (subject.kind == 3) {
        let data = unsafe_position<address>(subject.node);
        let tag = unsafe_position<u32>(unsafe_address(address_bits(data) + host.offsets.data_ownership));
        if ((tag == 1 || tag == 3) && host.data_maximum(subject.node) != 0) {
            return push_frame(parent,subject.node,output,0u64,WalkRole::Data,tag == 3,host);
        }
    }
    return parent;
}

address pop_frame(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow) {
    let frame = unsafe_position<WalkFrame>(current);
    if (frame.nested != address()) { host.drop_borrow(frame.nested); }
    free_bytes(current);
    return frame.parent;
}

extern "C" address cleanup_begin(Item subject,address output,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data_maximum)
    requires nonzero(host.owner_views) requires nonzero(host.initialize) {
    return push_subject(address(),subject,output,host);
}

extern "C" address cleanup_advance(address top,bool stored,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data_maximum) requires nonzero(host.owner_views)
    requires nonzero(host.child) requires nonzero(host.element) requires nonzero(host.initialize)
    requires nonzero(host.drop_borrow) requires nonzero(host.restrict)
    requires nonzero(host.unresolved) requires nonzero(host.merge) {
    address current = unsafe_position<address>(top);
    while (current != address()) {
        let frame = unsafe_position<WalkFrame>(current);
        if (frame.role == WalkRole::Owner || frame.role == WalkRole::Children) {
            if (frame.index < frame.count) {
                let child = returned_item(host.child(frame.node,frame.index));
                unsafe_position<WalkFrame>(current).index = frame.index + 1u64;
                address output = frame.role == WalkRole::Owner ? frame.nested : frame.output;
                if (child.kind == 4) {
                    let info = host.owner(child.node);
                    if ((info.flags & 1) != 0 && info.count != 0u64) {
                        current = push_frame(current,child.node,output,info.count,WalkRole::Children,false,host);
                    }
                } else if (child.kind == 3) {
                    current = push_subject(current,child,output,host);
                }
                continue;
            }
            if (frame.role == WalkRole::Owner) {
                if (frame.conditional) {
                    host.restrict(unsafe_address(address_bits(frame.node) + host.offsets.ownership),frame.nested);
                }
                host.merge(frame.output,frame.nested);
            }
        } else if (frame.role == WalkRole::Data) {
            let element = returned_item(host.element(frame.node));
            if (element.kind == 0) {
                unsafe_position<WalkFrame>(current).role = WalkRole::Awaiting;
                unsafe_position<address>(top) = current;
                return frame.node;
            }
            unsafe_position<WalkFrame>(current).role = WalkRole::FinishData;
            current = push_subject(current,element,frame.nested,host);
            continue;
        } else {
            if (frame.role == WalkRole::Awaiting && stored) { host.unresolved(frame.nested); }
            if (frame.conditional) {
                let data = unsafe_position<address>(frame.node);
                host.restrict(unsafe_address(address_bits(data) + host.offsets.data_ownership),frame.nested);
            }
            host.merge(frame.output,frame.nested);
        }
        current = pop_frame(current,host);
    }
    unsafe_position<address>(top) = address();
    return address();
}

extern "C" void cleanup_cancel(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow) {
    address frame = current;
    while (frame != address()) { frame = pop_frame(frame,host); }
}
struct ViewFrame { address node; u32 offset; bool check_conditional; CleanupInfo info; };
struct ViewStack { address data; u64 count; u64 capacity; };

void push_view_frame(inout ViewStack stack, ViewFrame frame) on cpu {
    if (stack.count >= stack.capacity) {
        u64 next = stack.capacity == 0u64 ? 8u64 : stack.capacity * 2u64;
        stack.data = realloc_bytes(stack.data, next * size_of<ViewFrame>());
        stack.capacity = next;
    }
    unsafe_position<ViewFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<ViewFrame>())) = frame;
    stack.count += 1u64;
}

extern "C" void views_selected(address node,u32 offset,address path,address context,CleanupInfo info,ViewHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset) {
 ViewStack stack = ViewStack(address(), 0u64, 0u64);
 ViewFrame cur = ViewFrame(node, offset, false, info);
 while (true) {
  if (cur.check_conditional && (cur.info.flags & 2) != 0) {
   host.selected(cur.node, cur.offset, path, context, cur.info);
  } else if ((cur.info.flags & 12) != 0) {
   host.fields(cur.node, cur.offset, path, context);
  } else {
   u64 rem = cur.info.count;
   while (rem > 0u64) {
    rem -= 1u64;
    let item = returned_item(host.child(cur.node, rem));
    if (item.kind == 4) {
     CleanupInfo next = host.inspect(item.node);
     if ((next.flags & 1) != 0) {
      push_view_frame(stack, ViewFrame(item.node, cur.offset + host.offset(cur.node, rem, cur.info.flags & 16), true, next));
     }
    }
   }
  }
  if (stack.count == 0u64) { break; }
  stack.count -= 1u64;
  cur = unsafe_position<ViewFrame>(unsafe_address(address_bits(stack.data) + stack.count * size_of<ViewFrame>()));
 }
 if (address_bits(stack.data) != 0u64) { free_bytes(stack.data); }
}
extern "C" void views_active(address node,u32 offset,address path,address context,CleanupInfo info,ViewHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset) {
 if((info.flags&2)!=0){host.selected(node,offset,path,context,info);}
 else{views_selected(node,offset,path,context,info,host);}
}
extern "C" void views(address node,u32 offset,address path,address context,CleanupInfo info,ViewHost host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset) {
 if((info.flags&1)!=0){views_active(node,offset,path,context,info,host);}
}
extern "C" void fields(address list,u64 count,u32 offset,address path,address root_ty,address context,ViewHost host) on cpu
 requires nonzero(host.word) requires nonzero(host.field) requires nonzero(host.emit) {
 u64 i=0u64;
 while(i<count){
  CleanupField field=host.field(list,i);u32 word=offset+field.word;u64 component=0u64;
  while(host.word(root_ty,component)!=word){component+=1u64;}
  host.emit(context,component,field.ty,path);
  i+=1u64;
 }
}

extern "C" UserInput user_input(bool wrapping,u64 count,bool cpu_application) on cpu {
    if(count != (wrapping ? 2u64 : 1u64)){return UserInput::Arity;}
    if(wrapping && !cpu_application){return UserInput::Target;}
    return UserInput::Ready;
}
extern "C" UserPayload user_payload(bool wrapping,bool owner,bool wrapper,bool resource) on cpu {
    if(wrapping){return resource ? UserPayload::Resource : UserPayload::Scalar;}
    if(!owner){return UserPayload::NeedOwner;}
    return wrapper ? UserPayload::Extract : UserPayload::NeedWrapper;
}
