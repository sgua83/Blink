module bootstrap.ownership_cleanup;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address memory) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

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
    address storage = HeapAlloc(GetProcessHeap(),0,bytes);
    if (storage == address()) { abort(); }
    address nested = address();
    if (owns_borrow) {
        usize mask = host.borrow_align - 1u64;
        nested = unsafe_address((address_bits(storage) + size_of<WalkFrame>() + mask) & ~mask);
        host.initialize(nested);
    }
    unsafe_position<WalkFrame>(storage) = WalkFrame(parent,node,output,nested,0u64,count,role,conditional);
    return storage;
}

address push_subject(address parent,CleanupNode subject,address output,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data) requires nonzero(host.owner_views)
    requires nonzero(host.initialize) {
    if (subject.kind == Kind::Owned) {
        let info = host.owner(subject.node);
        if ((info.flags & 1) == 0) { return parent; }
        host.owner_views(subject.node,output,info);
        if (info.count == 0u64) { return parent; }
        return push_frame(parent,subject.node,output,info.count,WalkRole::Owner,(info.flags & 2) != 0,host);
    }
    if (subject.kind == Kind::Data) {
        let info = host.data(subject.node);
        if ((info & 1) != 0) { return push_frame(parent,subject.node,output,0u64,WalkRole::Data,(info & 2) != 0,host); }
    }
    return parent;
}

address pop_frame(address current,CleanupHost host) on cpu requires nonzero(host.drop_borrow) {
    let frame = unsafe_position<WalkFrame>(current);
    if (frame.nested != address()) { host.drop_borrow(frame.nested); }
    HeapFree(GetProcessHeap(),0,current);
    return frame.parent;
}

extern "C" address cleanup_begin(CleanupNode subject,address output,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data) requires nonzero(host.owner_views)
    requires nonzero(host.initialize) {
    return push_subject(address(),subject,output,host);
}

extern "C" address cleanup_advance(address top,bool stored,CleanupHost host) on cpu
    requires nonzero(host.owner) requires nonzero(host.data) requires nonzero(host.owner_views)
    requires nonzero(host.child) requires nonzero(host.element) requires nonzero(host.initialize)
    requires nonzero(host.drop_borrow) requires nonzero(host.restrict_owner) requires nonzero(host.restrict_data)
    requires nonzero(host.unresolved) requires nonzero(host.merge) {
    address current = unsafe_position<address>(top);
    while (current != address()) {
        let frame = unsafe_position<WalkFrame>(current);
        if (frame.role == WalkRole::Owner || frame.role == WalkRole::Children) {
            if (frame.index < frame.count) {
                let child = host.child(frame.node,frame.index);
                unsafe_position<WalkFrame>(current).index = frame.index + 1u64;
                address output = frame.role == WalkRole::Owner ? frame.nested : frame.output;
                if (child.kind == Kind::Owned) {
                    let info = host.owner(child.node);
                    if ((info.flags & 1) != 0 && info.count != 0u64) {
                        current = push_frame(current,child.node,output,info.count,WalkRole::Children,false,host);
                    }
                } else if (child.kind == Kind::Data) {
                    current = push_subject(current,child,output,host);
                }
                continue;
            }
            if (frame.role == WalkRole::Owner) {
                if (frame.conditional) { host.restrict_owner(frame.node,frame.nested); }
                host.merge(frame.output,frame.nested);
            }
        } else if (frame.role == WalkRole::Data) {
            let element = host.element(frame.node);
            if (element.kind == Kind::Unknown) {
                unsafe_position<WalkFrame>(current).role = WalkRole::Awaiting;
                unsafe_position<address>(top) = current;
                return frame.node;
            }
            unsafe_position<WalkFrame>(current).role = WalkRole::FinishData;
            current = push_subject(current,element,frame.nested,host);
            continue;
        } else {
            if (frame.role == WalkRole::Awaiting && stored) { host.unresolved(frame.nested); }
            if (frame.conditional) { host.restrict_data(frame.node,frame.nested); }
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
extern "C" void views(address node,u32 offset,address path,address context,Info info,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset) {
 if((info.flags&1)!=0){views_active(node,offset,path,context,info,host);}
}
extern "C" void views_active(address node,u32 offset,address path,address context,Info info,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset) {
 if((info.flags&2)!=0){host.selected(node,offset,path,context,info);}
 else{views_selected(node,offset,path,context,info,host);}
}
extern "C" void views_selected(address node,u32 offset,address path,address context,Info info,Host host) on cpu
 requires nonzero(host.inspect) requires nonzero(host.selected) requires nonzero(host.fields)
 requires nonzero(host.child) requires nonzero(host.offset) {
 if((info.flags&12)!=0){host.fields(node,offset,path,context);return;}
 u64 i=0u64;
 while(i<info.count){
  address child=host.child(node,i);
  if(address_bits(child)!=0u64){
   Info next=host.inspect(child);
   if((next.flags&1)!=0){views_active(child,offset+host.offset(node,i,info.flags&16),path,context,next,host);}
  }
  i+=1u64;
 }
}
extern "C" void fields(address list,u64 count,u32 offset,address path,address context,Host host) on cpu
 requires nonzero(host.word) requires nonzero(host.field) requires nonzero(host.emit) {
 u64 i=0u64;
 while(i<count){
  Field field=host.field(list,i);u32 word=offset+field.word;u64 component=0u64;
  while(host.word(context,component)!=word){component+=1u64;}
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
