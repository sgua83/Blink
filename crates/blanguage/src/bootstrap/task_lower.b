module bootstrap.task_lower;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import bootstrap.stage_fusion;
import codec.ir_dataflow;
import codec.ir_origin_store;
import codec.builtin_type;
import bootstrap.call_execution;
import blink.windows.native_rows;

const usize NO_REGISTER=18446744073709551615u64;
const usize WORKER_ARGUMENT=2u64;
const usize RETAINED_ARGUMENTS=4u64;
const usize TASK_TYPE_COUNT=3u64;

const usize INPUT_ARGUMENT=1u64;

struct CallSite { address input; address result; usize worker; usize selector; };

TaskText task_text(Span bytes) on cpu { return TaskText(bytes.data,bytes.count); }

usize task_register(Span arguments,usize index,Host ir) on cpu requires nonzero(ir.inspect) {
    if(index>=arguments.count){return NO_REGISTER;}
    let argument=ir.inspect(node_at(arguments,index,N_ARGUMENT));
    if(argument.tag!=0 || argument.first.count==0u64){return NO_REGISTER;}
    return word_at(argument.first,0u64);
}

CallSite call_site(View call,Host ir) on cpu requires nonzero(ir.inspect) {
    address input=address();
    if(INPUT_ARGUMENT<call.first.count){
        let argument=ir.inspect(node_at(call.first,INPUT_ARGUMENT,N_ARGUMENT));
        if(argument.tag==ARGUMENT_REFERENCE){input=argument.first.data;}
    }
    return CallSite(input,call.right.data,task_register(call.first,WORKER_ARGUMENT,ir),
                    task_register(call.first,RETAINED_ARGUMENTS,ir));
}

address advance(address data,usize size) on cpu {
    return unsafe_address(address_bits(data)+size);
}

bool same_bytes(address first, address second, usize count) on cpu {
    usize index = 0u64;
    while (index < count) {
        if (unsafe_position<u8>(advance(first, index)) != unsafe_position<u8>(advance(second, index))) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

void copy_text(address destination, TaskText source) on cpu {
    copy_bytes(destination, source.data, source.count);
}

TaskText join(TaskText first, TaskText second) on cpu {
    address bytes = alloc_bytes(first.count + second.count);
    copy_text(bytes, first);
    copy_text(advance(bytes, first.count), second);
    return TaskText(bytes, first.count + second.count);
}

TaskText numbered(TaskText prefix, TaskText mode, usize number, TaskText tail) on cpu {
    array<u8, 20> digits = array<u8, 20>(u8(0));
    u32 at = 19;
    usize remaining = number;
    for (index in 0..20) {
        at = 19 - index;
        digits[at] = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
        if (remaining == 0u64) { break; }
    }
    usize digit_count = 20u64 - u64(at);
    usize stem = prefix.count + mode.count;
    usize length = stem + digit_count + tail.count;
    address bytes = alloc_bytes(length);
    copy_text(bytes, prefix);
    copy_text(advance(bytes, prefix.count), mode);
    copy_text(advance(bytes, stem), TaskText(advance(address_of(digits[0]), u64(at)), digit_count));
    copy_text(advance(bytes, stem + digit_count), tail);
    return TaskText(bytes, length);
}

bool is_start(TaskText target) on cpu {
    array<u8, 16> spelling_bytes = "blink_task_start";
    TaskText spelling = TaskText(address_of(spelling_bytes[0]), 16u64);
    return target.count == spelling.count && same_bytes(target.data, spelling.data, spelling.count);
}

struct BoundTask {
    TaskKey key; TaskText name; usize type_index; usize entry;
};

u32 bind_body(address context,usize index,BindBody body,TaskText symbol,address bindings,Host ir,
    cfn<u32,address,usize,Span,TaskText,address,AddressBook> rewrite) on cpu
    requires nonzero(ir.inspect) requires nonzero(rewrite) {
    let addresses=collect_addresses(body.code,body.registers,ir);
    let status=addresses.found==0 ? 0 : rewrite(context,index,body.code,symbol,bindings,addresses);
    release_addresses(addresses);
    return status;
}

extern "C" u32 bind(address context,BindBody root_body,u32 has_root,address bodies,usize functions,TaskText prefix,Host ir,
    cfn<u32,address,usize,Span,TaskText,address,AddressBook> rewrite,
    cfn<void,address,TaskText,usize> publish) on cpu
    requires nonzero(ir.inspect) requires nonzero(rewrite) requires nonzero(publish) {
    array<u8,11> suffix="_task_start";
    TaskText symbol=join(prefix,TaskText(address_of(suffix[0]),11u64));
    ReadList bindings=ReadList(ReadStorage(address(),0u64),0u64);
    let table=address_of(bindings);
    u32 status=has_root==0 ? 0 : bind_body(context,NO_REGISTER,root_body,symbol,table,ir,rewrite);
    usize index=0u64;
    while(status==0 && index<functions) {
        let body=unsafe_position<BindBody>(advance(bodies,index*size_of<BindBody>()));
        status=bind_body(context,index,body,symbol,table,ir,rewrite);
        index+=1u64;
    }
    index=0u64;
    while(index<bindings.count){
        let task=unsafe_position<BoundTask>(read_row(bindings.storage,index,size_of<BoundTask>()));
        if(status==0){publish(context,task.name,task.entry);}
        else{release_entry(task.entry);}
        free_bytes(task.name.data);
        index+=1u64;
    }
    release_reads(bindings.storage);
    free_bytes(symbol.data);
    return status;
}

// Each name is a loan from the checked source body. Rewrites consume a
// separate body, so the original instructions outlive every task binding.
struct AddressScan { address rows; usize registers; u32 found; };

address row_at(address rows,usize index) on cpu {
    return advance(rows,index*size_of<TaskText>());
}

void scan_starts(Span code,inout AddressScan scan,u32 rewrite,Host ir) on cpu requires nonzero(ir.inspect) {
    usize index=0u64;
    while(index<code.count){
        View inst=ir.inspect(node_at(code,index,N_INSTRUCTION));
        if(inst.tag==OP_FUNCTION_ADDRESS){
            let target=ir.inspect(inst.left);
            if(target.tag==1){
                if(scan.rows==address()){
                    scan.rows=alloc_zeroed(scan.registers*size_of<TaskText>());
                }
                unsafe_position<TaskText>(row_at(scan.rows,inst.a))=task_text(target.first);
            }
        }else if(inst.tag==OP_INVOKE && rewrite!=0){
            let target=ir.inspect(ir.inspect(inst.left).left);
            if(target.tag==0 && is_start(task_text(target.second))){scan.found=1;}
        }else if(inst.tag==OP_SCOPE){
            scan_starts(inst.first,scan,rewrite,ir);
        }else if(inst.tag==OP_CLEANUP){
            scan_starts(inst.first,scan,0,ir);
        }else if(inst.tag==OP_BRANCH || inst.tag==OP_LOOP_VALUE){
            scan_starts(inst.first,scan,rewrite,ir);
            scan_starts(inst.second,scan,rewrite,ir);
        }
        index+=1u64;
    }
}

AddressBook collect_addresses(Span code,usize registers,Host ir) on cpu
    requires nonzero(ir.inspect) {
    AddressScan scan=AddressScan(address(),registers,0);
    scan_starts(code,scan,1,ir);
    return AddressBook(scan.rows,scan.found);
}

void release_addresses(AddressBook book) on cpu {
    free_bytes(book.rows);
}

TaskText lookup(AddressBook book,usize index) on cpu {
    if(index==NO_REGISTER || book.rows==address()){return TaskText(address(),0u64);}
    return unsafe_position<TaskText>(row_at(book.rows,index));
}

bool same_task_text(TaskText left,TaskText right) on cpu {
    if(left.count!=right.count){return false;}
    if(left.count==0u64){return (left.data==address())==(right.data==address());}
    return same_bytes(left.data,right.data,left.count);
}

bool same_task_key(TaskKey left,TaskKey right,RewriteHost host) on cpu
    requires nonzero(host.same_type) {
    return same_task_text(left.worker,right.worker) && same_task_text(left.selector,right.selector)
        && host.same_type(left.input,right.input)!=0 && host.same_type(left.result,right.result)!=0;
}

u32 bind_start(address context,CallSite call,AddressBook book,address bindings,RewriteHost host,write BoundTask destination) on cpu
    requires nonzero(host.same_type) requires nonzero(host.create)
    ensures initialized(destination,returned==0) {
    if(call.input==address()){return 1;}
    if(call.worker==NO_REGISTER){return 2;}
    let worker=lookup(book,call.worker);
    if(worker.data==address()){return 3;}
    if(call.result==address()){return 4;}
    let key=TaskKey(worker,call.input,call.result,lookup(book,call.selector));
    let table=unsafe_position<ReadList>(bindings);
    let stride=size_of<BoundTask>();
    usize index=0u64;
    while(index<table.count){
        let binding=unsafe_position<BoundTask>(read_row(table.storage,index,stride));
        if(same_task_key(binding.key,key,host)){break;}
        index+=1u64;
    }
    if(index==table.count){
        let created=host.create(context,key);
        if(created.status!=0){return created.status;}
        array<u8,5> marker="@task";
        let name=numbered(worker,TaskText(address_of(marker[0]),5u64),index,TaskText(address(),0u64));
        let row=append_read(unsafe_position<ReadList>(bindings),stride);
        unsafe_position<BoundTask>(row)=BoundTask(key,name,created.type_index,created.entry);
    }
    destination=unsafe_position<BoundTask>(read_row(unsafe_position<ReadList>(bindings).storage,index,stride));
    return 0;
}

struct RewriteFrame {
    address block;
    Span original;
    Span tail;
    usize index;
    bool detached;
    bool visited_children;
};

void push_rewrite_frame(inout ReadList stack, RewriteFrame frame) on cpu {
    address slot = append_read(stack, size_of<RewriteFrame>());
    unsafe_position<RewriteFrame>(slot) = frame;
}

extern "C" u32 rewrite_block(address block,Span original,address context,AddressBook book,TaskText symbol,address bindings,RewriteHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.inst_stride)
    requires nonzero(host.same_type) requires nonzero(host.create)
    requires nonzero(host.reg) requires nonzero(host.entry_address)
    requires nonzero(host.emit) requires nonzero(host.start) {
    ReadList stack=ReadList(ReadStorage(address(),0u64),0u64);
    push_rewrite_frame(stack,RewriteFrame(block,original,native_list_span(block,host.inst_stride),0u64,false,false));
    u32 status=0;
    while(stack.count!=0u64){
        address slot=read_row(stack.storage,stack.count-1u64,size_of<RewriteFrame>());
        RewriteFrame frame=unsafe_position<RewriteFrame>(slot);
        if(status!=0 || frame.index>=frame.original.count){
            if(frame.detached){
                usize rest=frame.index;
                while(rest<frame.tail.count){
                    origin_rows_push(frame.block,node_at(frame.tail,rest,N_INSTRUCTION).data,host.inst_stride);
                    rest+=1u64;
                }
                origin_rows_free_buffer(frame.tail.data);
            }
            stack.count-=1u64;
            continue;
        }
        address output=node_at(frame.tail,frame.index,N_INSTRUCTION).data;
        let inst=host.ir.inspect(node_at(frame.original,frame.index,N_INSTRUCTION));
        if(!frame.visited_children && (inst.tag==OP_SCOPE || inst.tag==OP_BRANCH || inst.tag==OP_LOOP_VALUE)){
            unsafe_position<RewriteFrame>(slot).visited_children=true;
            let children=instruction_storage(output);
            if(inst.tag!=OP_SCOPE){
                push_rewrite_frame(stack,RewriteFrame(children.second_code,inst.second,native_list_span(children.second_code,host.inst_stride),0u64,false,false));
            }
            push_rewrite_frame(stack,RewriteFrame(children.first_code,inst.first,native_list_span(children.first_code,host.inst_stride),0u64,false,false));
            continue;
        }
        if(inst.tag==OP_INVOKE){
            let call=host.ir.inspect(inst.left);
            let target=host.ir.inspect(call.left);
            if(target.tag==0 && is_start(task_text(target.second))){
                BoundTask destination;
                let bound=bind_start(context,call_site(call,host.ir),book,bindings,host,destination);
                if(bound==0){
                    if(!frame.detached){
                        OriginRows prev=origin_rows_detach_prefix(frame.block,frame.index,host.inst_stride);
                        frame.tail=Span(prev.data,prev.count,host.inst_stride);
                        frame.detached=true;
                        unsafe_position<RewriteFrame>(slot).tail=frame.tail;
                        unsafe_position<RewriteFrame>(slot).detached=true;
                    }
                    let entry_scalar=u8(u32(BuiltinScalar::U64));
                    let entry=host.reg(context,entry_scalar);
                    host.entry_address(frame.block,entry,destination.name);
                    let type_register=host.reg(context,NATIVE_U32);
                    write_constant(host.instruction,type_register,NATIVE_U32,destination.type_index);
                    host.emit(frame.block,host.instruction);
                    let patch=StartRewrite(symbol,entry,type_register,WORKER_ARGUMENT,RETAINED_ARGUMENTS,entry_scalar,NATIVE_U32);
                    host.start(frame.block,node_at(frame.tail,frame.index,N_INSTRUCTION).data,patch);
                    unsafe_position<RewriteFrame>(slot).index=frame.index+1u64;
                    unsafe_position<RewriteFrame>(slot).visited_children=false;
                    continue;
                }
                status=bound;
            }
        }
        if(frame.detached){origin_rows_push(frame.block,output,host.inst_stride);}
        unsafe_position<RewriteFrame>(slot).index=frame.index+1u64;
        unsafe_position<RewriteFrame>(slot).visited_children=false;
    }
    release_reads(stack.storage);
    return status;
}

bool publish_position(address context,usize field,usize parameter,TaskText original,
    TaskText prefix,usize position,CallAccess access,cfn<void,address,usize,usize,TaskText> publish) on cpu
    requires nonzero(publish) {
    if(original.count<prefix.count || !same_bytes(original.data,prefix.data,prefix.count)){return false;}
    usize split=prefix.count;
    while(split<original.count && unsafe_position<u8>(advance(original.data,split))!=u8(58)){split+=1u64;}
    let tail=TaskText(advance(original.data,split),original.count-split);
    array<u8,6> inout_mode="inout:";
    array<u8,6> write_mode="write:";
    let mode=access==CallAccess::InOut
        ? TaskText(address_of(inout_mode[0]),6u64)
        : TaskText(address_of(write_mode[0]),6u64);
    let name=numbered(prefix,mode,position,tail);
    publish(context,field,parameter,name);
    free_bytes(name.data);
    return true;
}

bool is_literal<const N:u32>(TaskText name, array<u8, N> lit) on cpu {
 return name.count == usize(N) && same_bytes(name.data, address_of(lit[0]), usize(N));
}

Role entry_role(TaskText name) on cpu {
 if(is_literal(name,"__blink_frame")){return Role::Frame;}
 if(is_literal(name,"__blink_task_return_source")){return Role::ReturnSource;}
 if(is_literal(name,"__blink_task_completion")){return Role::Completion;}
 return Role::Ordinary;
}

struct EntryPointer { EntryAddress words; usize index; };
struct EntryReference { EntryPointer pointer; u32 word; };
struct EntryComponent { u32 offset; u8 scalar; };
struct EntryType { u32 size; u32 alignment; Span name; Span parts; };
struct EntryArgument {
 Node type; Span values; usize first; EntryReference reference; CallAccess access; u32 position;
};
struct EntryTarget { TaskText name; };
struct EntryInvoke {
 EntryTarget target; Span arguments; Span values; Node result; usize first; usize error; u32 fallible;
};
struct EntryInstruction { View ir; EntryPointer pointer; };
struct EntryBody {
 ReadList code; ReadList registers; ReadList arguments; ReadList layouts; address ids;
 EntryInvoke worker; EntryInvoke selector; EntryInstruction raise; Node parameter; usize zero;
};

const u32 ENTRY_BINARY=33;
const u32 ENTRY_TYPE=36;
const u32 ENTRY_NOT_EQUAL=1;
const u32 ENTRY_BINARY_COMPARE=7;

Span empty_span() on cpu { return Span(address(),0u64,0u64); }
View entry_view(u32 tag) on cpu {
 return View(tag,0u64,0u64,0u64,0u64,empty_span(),empty_span(),empty_node(),empty_node());
}

address entry_instruction(inout EntryBody body,View value,EntryPointer pointer) on cpu {
 let slot=append_read(body.code,size_of<EntryInstruction>());
 unsafe_position<EntryInstruction>(slot)=EntryInstruction(value,pointer);
 return slot;
}
EntryPointer empty_pointer() on cpu { return EntryPointer(EntryAddress(0u64,0u64),0u64); }

usize entry_register(inout EntryBody body,u8 scalar) on cpu {
 let reg=body.registers.count;
 unsafe_position<u8>(append_read(body.registers,size_of<u8>()))=scalar;
 return reg;
}

usize entry_constant(inout EntryBody body,u8 scalar) on cpu {
 let reg=entry_register(body,scalar);
 View ir=entry_view(OP_CONSTANT);
 ir.a=reg;
 ir.c=usize(scalar);
 entry_instruction(body,ir,empty_pointer());
 return reg;
}

usize entry_load(inout EntryBody body,u8 scalar,EntryAddress base,u32 word) on cpu {
 let reg=entry_register(body,scalar);
 View ir=entry_view(OP_LOAD_INDEXED);
 ir.a=reg;
 ir.b=body.zero;
 ir.c=usize(word);
 entry_instruction(body,ir,EntryPointer(base,body.zero));
 return reg;
}

void entry_store(inout EntryBody body,EntryAddress base,u32 word,usize value) on cpu {
 View ir=entry_view(OP_STORE_INDEXED);
 ir.a=body.zero;
 ir.b=value;
 ir.c=usize(word);
 entry_instruction(body,ir,EntryPointer(base,body.zero));
}

Node entry_type(inout EntryBody body,View layout,Host ir) on cpu requires nonzero(ir.inspect) {
 let stride=size_of<EntryComponent>();
 let bytes=layout.second.count*stride;
 let record=alloc_bytes(size_of<EntryType>()+bytes+layout.first.count);
 let parts=advance(record,size_of<EntryType>());
 let name=advance(parts,bytes);
 copy_text(name,TaskText(layout.first.data,layout.first.count));
 usize index=0u64;
 while(index<layout.second.count){
  let item=ir.inspect(node_at(layout.second,index,N_COMPONENT));
  unsafe_position<EntryComponent>(advance(parts,index*stride))=EntryComponent(u32(item.a),u8(item.c));
  index+=1u64;
 }
 unsafe_position<EntryType>(record)=EntryType(u32(layout.a),u32(layout.b),Span(name,layout.first.count,1u64),
     Span(parts,layout.second.count,stride));
 unsafe_position<address>(append_read(body.layouts,size_of<address>()))=record;
 return Node(record,ENTRY_TYPE);
}

TaskText entry_name(TaskText original) on cpu {
 let name=alloc_bytes(original.count);
 copy_text(name,original);
 return TaskText(name,original.count);
}

void entry_value(inout EntryBody body,Node type,usize first,usize count) on cpu {
 let item=append_read(body.arguments,size_of<EntryArgument>());
 unsafe_position<EntryArgument>(item)=EntryArgument(type,Span(address(),count,size_of<usize>()),first,
     EntryReference(empty_pointer(),0),CallAccess::Value,0);
}

void entry_reference(inout EntryBody body,Node type,CallAccess access,EntryAddress base,u32 word) on cpu {
 let item=append_read(body.arguments,size_of<EntryArgument>());
 unsafe_position<EntryArgument>(item)=EntryArgument(type,empty_span(),0u64,
     EntryReference(EntryPointer(base,body.zero),word),access,1);
}

void entry_call(inout EntryBody body,address call) on cpu {
 View ir=entry_view(OP_INVOKE);
 ir.left=Node(call,N_CALL);
 entry_instruction(body,ir,empty_pointer());
}

void entry_failure(inout EntryBody body,usize error) on cpu {
 let zero=entry_constant(body,u8(u32(BuiltinScalar::U64)));
 let failed=entry_register(body,u8(u32(BuiltinScalar::Bool)));
 View compare=entry_view(OP_BINARY);
 compare.a=failed;
 compare.b=error;
 compare.c=zero;
 compare.d=1u64;
 entry_instruction(body,compare,empty_pointer());
 body.raise.ir=entry_view(OP_RAISE);
 body.raise.ir.a=error;
 View branch=entry_view(OP_BRANCH);
 branch.a=failed;
 branch.first=Span(address_of(body.raise),1u64,size_of<EntryInstruction>());
 entry_instruction(body,branch,empty_pointer());
}

Span entry_ids(address ids,usize first,usize count) on cpu {
 return Span(advance(ids,first*size_of<usize>()),count,size_of<usize>());
}

void finish_entry(inout EntryBody body) on cpu {
 let ids=alloc_bytes(body.registers.count*size_of<usize>());
 body.ids=ids;
 usize at=0u64;
 while(at<body.registers.count){
  unsafe_position<usize>(advance(ids,at*size_of<usize>()))=at;
  at+=1u64;
 }
 at=0u64;
 let stride=size_of<EntryArgument>();
 while(at<body.arguments.count){
  let row=read_row(body.arguments.storage,at,stride);
  if(unsafe_position<EntryArgument>(row).position==0){
   let argument=unsafe_position<EntryArgument>(row);
   unsafe_position<EntryArgument>(row).values=entry_ids(ids,argument.first,argument.values.count);
  }
  at+=1u64;
 }
 body.worker.arguments.data=body.arguments.storage.data;
 body.worker.values=entry_ids(ids,body.worker.first,body.worker.values.count);
 body.selector.arguments.data=read_row(body.arguments.storage,body.worker.arguments.count,stride);
}

extern "C" void release_entry(usize owner) on cpu {
 let storage=unsafe_address(owner);
 let body=unsafe_position<EntryBody>(storage);
 usize at=0u64;
 while(at<body.layouts.count){
  free_bytes(unsafe_position<address>(read_row(body.layouts.storage,at,size_of<address>())));
  at+=1u64;
 }
 release_reads(body.layouts.storage);
 release_reads(body.code.storage);
 release_reads(body.registers.storage);
 release_reads(body.arguments.storage);
 free_bytes(body.worker.target.name.data);
 free_bytes(body.selector.target.name.data);
 free_bytes(body.ids);
 free_bytes(storage);
}

extern "C" View inspect_entry(Node node) on cpu {
 if(node.kind==N_INSTRUCTION){
  let row=unsafe_position<EntryInstruction>(node.data);
  View ir=row.ir;
  if(ir.tag==OP_LOAD_INDEXED || ir.tag==OP_STORE_INDEXED){
   ir.left=Node(address_of(unsafe_position<EntryInstruction>(node.data).pointer),N_INDEXED);
  }else if(ir.tag==OP_INVOKE){
   let call=unsafe_position<EntryInvoke>(ir.left.data);
   ir.first=call.values;
   if(call.fallible!=0){
    ir.second=Span(address_of(unsafe_position<EntryInvoke>(ir.left.data).error),1u64,size_of<usize>());
   }
  }else if(ir.tag==OP_BINARY){
   ir.left=Node(node.data,N_COMPARISON);
   ir.right=Node(node.data,ENTRY_BINARY);
  }
  return ir;
 }
 if(node.kind==N_CALL){
  let call=unsafe_position<EntryInvoke>(node.data);
  View ir=entry_view(0);
  ir.first=call.arguments;
  ir.left=Node(address_of(unsafe_position<EntryInvoke>(node.data).target),N_TARGET);
  ir.right=call.result;
  ir.a=call.error;
  ir.b=usize(call.fallible);
  return ir;
 }
 if(node.kind==N_TARGET){
  let target=unsafe_position<EntryTarget>(node.data);
  View ir=entry_view(1);
  ir.first=Span(target.name.data,target.name.count,1u64);
  return ir;
 }
 if(node.kind==N_ARGUMENT){
  let argument=unsafe_position<EntryArgument>(node.data);
  View ir=entry_view(argument.position);
  if(argument.position!=0){
   ir.a=usize(u32(argument.access));
   ir.second=unsafe_position<EntryType>(argument.type.data).parts;
   ir.left=Node(address_of(unsafe_position<EntryArgument>(node.data).reference),N_REFERENCE);
  }else{
   ir.first=argument.values;
   ir.right=argument.type;
  }
  return ir;
 }
 if(node.kind==N_REFERENCE){
  View ir=entry_view(0);
  ir.a=usize(unsafe_position<EntryReference>(node.data).word);
  ir.left=Node(node.data,N_STORAGE);
  return ir;
 }
 if(node.kind==N_STORAGE){
  View ir=entry_view(STORAGE_INDEXED);
  ir.left=Node(address_of(unsafe_position<EntryReference>(node.data).pointer),N_INDEXED);
  return ir;
 }
 if(node.kind==N_INDEXED){
  View ir=entry_view(INDEXED_POINTER);
  ir.first=Span(address_of(unsafe_position<EntryPointer>(node.data).words),2u64,size_of<usize>());
  ir.a=unsafe_position<EntryPointer>(node.data).index;
  ir.b=1u64;
  return ir;
 }
 if(node.kind==ENTRY_TYPE){
  let type=unsafe_position<EntryType>(node.data);
  View ir=entry_view(0);
  ir.a=usize(type.size);
  ir.b=usize(type.alignment);
  ir.first=type.name;
  ir.second=type.parts;
  return ir;
 }
 if(node.kind==N_COMPONENT){
  let part=unsafe_position<EntryComponent>(node.data);
  View ir=entry_view(0);
  ir.a=usize(part.offset);
  ir.b=usize(scalar_storage_bits(u32(part.scalar))/8);
  ir.c=usize(part.scalar);
  return ir;
 }
 if(node.kind==N_SCALAR_AT){
  let index=unsafe_position<SpanIndex>(node.data);
  let item=node_at(index.values,index.index,N_SCALAR);
  return entry_view(u32(unsafe_position<u8>(item.data)));
 }
 if(node.kind==N_SCALAR){return entry_view(u32(unsafe_position<u8>(node.data)));}
 if(node.kind==N_COMPARISON){return entry_view(ENTRY_NOT_EQUAL);}
 return entry_view(ENTRY_BINARY_COMPARE+ENTRY_NOT_EQUAL);
}


u32 build_entry(inout EntryBody body,address context,EntrySpec spec,TaskText worker,TaskText selector,Host ir,
 cfn<u32,address,usize,address,u32> check_valid,cfn<void,address,usize,usize,TaskText> publish) on cpu
 requires nonzero(ir.inspect) requires nonzero(check_valid) requires nonzero(publish) {
 let input_buffer=EntryAddress(2u64,3u64);
 let output_buffer=EntryAddress(4u64,5u64);
 let u32_scalar=u8(u32(BuiltinScalar::U32));
 let pointer=entry_type(body,ir.inspect(spec.pointer),ir);
 body.parameter=pointer;
 usize inputs=0u64;
 while(inputs<6u64){
  entry_register(body,u32_scalar);
  inputs+=1u64;
 }
 body.zero=entry_constant(body,u32_scalar);
 Span results=Span(address(),0u64,0u64);
 Node result_type=empty_node();
 u32 result_bytes=0;
 if(spec.result.data!=address()){
  let result=ir.inspect(spec.result);
  results=result.second;
  result_type=entry_type(body,result,ir);
  result_bytes=u32(result.a);
 }
 array<u8,16> owned_prefix_bytes="owned-reference:";
 let owned_prefix=TaskText(address_of(owned_prefix_bytes[0]),16u64);
 usize position=spec.first_type+TASK_TYPE_COUNT;
 usize index=0u64;
 usize argument=0u64;
 while(index<spec.parameter_count){
  EntryParameter parameter=unsafe_position<EntryParameter>(advance(spec.parameters,index*size_of<EntryParameter>()));
  let layout=ir.inspect(parameter.type);
  let role=entry_role(TaskText(layout.first.data,layout.first.count));
  if(role==Role::ReturnSource){
   if(spec.result.data==address()){return 11;}
   let abi=entry_type(body,layout,ir);   entry_reference(body,abi,CallAccess::Write,output_buffer,result_bytes);
  }else if(role==Role::Frame){
   if(layout.a!=0){
    let abi=entry_type(body,layout,ir);
    entry_value(body,abi,0u64,2u64);
   }
  }else{
   if(argument==(spec.input_count+spec.output_count)){
    return role==Role::Completion ? 12 : 13;
   }
   let output=argument>=spec.input_count;
   let field_index=output ? argument-spec.input_count : argument;
   let slots=output ? spec.outputs : spec.inputs;
   let field=unsafe_position<EntrySlot>(advance(slots,field_index*size_of<EntrySlot>()));
   let buffer=output ? output_buffer : input_buffer;
   argument+=1u64;
   if(role==Role::Completion){
    let abi=entry_type(body,layout,ir);    entry_reference(body,abi,CallAccess::InOut,buffer,field.offset);
   }else if(parameter.reference!=0){
    if(check_valid(context,index,field.ty,parameter.reference)==0){return 14;}
    let low=entry_load(body,u32_scalar,buffer,field.offset);
    let high=entry_load(body,u32_scalar,buffer,field.offset+u32(size_of<u32>()));
    let abi=entry_type(body,layout,ir);    entry_reference(body,abi,parameter.access,EntryAddress(low,high),0);
    if(!output && publish_position(context,field_index,index,field.name,owned_prefix,position,parameter.access,publish)){
     position+=1u64;
    }
   }else{
    if(check_valid(context,index,field.ty,0)==0){return 15;}
    usize first=0u64;
    if(layout.second.count!=0u64){
     let component=ir.inspect(node_at(layout.second,0u64,N_COMPONENT));
     first=entry_load(body,u8(component.c),buffer,field.offset+u32(component.a));
     usize part=1u64;
     while(part<layout.second.count){
      let next=ir.inspect(node_at(layout.second,part,N_COMPONENT));
      entry_load(body,u8(next.c),buffer,field.offset+u32(next.a));
      part+=1u64;
     }
    }
    if(layout.a!=0){
     let abi=entry_type(body,layout,ir);
     entry_value(body,abi,first,layout.second.count);
    }
   }
  }
  index+=1u64;
 }
 if(argument<(spec.input_count+spec.output_count)){return 16;}
 let first=body.registers.count;
 usize part=0u64;
 while(part<results.count){
  let component=ir.inspect(node_at(results,part,N_COMPONENT));
  entry_register(body,u8(component.c));
  part+=1u64;
 }
 usize error=0u64;
 if(spec.fallible!=0){error=entry_register(body,u8(u32(BuiltinScalar::U64)));}
 body.worker=EntryInvoke(EntryTarget(entry_name(worker)),Span(address(),body.arguments.count,size_of<EntryArgument>()),
     Span(address(),results.count,size_of<usize>()),result_type,first,error,spec.fallible);
 entry_call(body,address_of(body.worker));
 if(spec.fallible!=0){entry_failure(body,error);}
 part=0u64;
 while(part<results.count){
  let component=ir.inspect(node_at(results,part,N_COMPONENT));
  entry_store(body,output_buffer,u32(component.a),first+part);
  part+=1u64;
 }
 if(selector.data!=address()){
  entry_value(body,pointer,input_buffer.low,2u64);
  entry_value(body,pointer,output_buffer.low,2u64);
  body.selector=EntryInvoke(EntryTarget(entry_name(selector)),Span(address(),2u64,size_of<EntryArgument>()),empty_span(),empty_node(),0u64,0u64,0);
  entry_call(body,address_of(body.selector));
 }
 return 0;
}

extern "C" EntryCreate emit_entry(address context,EntrySpec spec,TaskText worker,TaskText selector,Host ir,
 cfn<u32,address,usize,address,u32> valid,cfn<void,address,usize,usize,TaskText> publish_position) on cpu
 requires nonzero(ir.inspect) requires nonzero(valid) requires nonzero(publish_position) {
 let owner=alloc_bytes(size_of<EntryBody>());
 let storage=ReadList(ReadStorage(address(),0u64),0u64);
 let empty_call=EntryInvoke(EntryTarget(TaskText(address(),0u64)),empty_span(),empty_span(),empty_node(),0u64,0u64,0);
 unsafe_position<EntryBody>(owner)=EntryBody(storage,storage,storage,storage,address(),empty_call,empty_call,
     EntryInstruction(entry_view(0),empty_pointer()),empty_node(),0u64);
 let status=build_entry(unsafe_position<EntryBody>(owner),context,spec,worker,selector,ir,valid,publish_position);
 if(status!=0){
  release_entry(address_bits(owner));
  return EntryCreate(0u64,status);
 }
 finish_entry(unsafe_position<EntryBody>(owner));
 return EntryCreate(address_bits(owner),status);
}

usize copy_task_err(address out, usize cap, address src, usize len) on cpu {
 let n = len < cap ? len : cap;
 if (n > 0u64) { copy_bytes(out, src, n); }
 return n;
}

extern "C" usize format_task_error(u32 status, address out, usize cap) on cpu {
 if (status == 1) { array<u8,39> msg="task start needs an actual input packet"; return copy_task_err(out,cap,address_of(msg[0]),39u64); }
 if (status == 2) { array<u8,31> msg="task start needs a bound worker"; return copy_task_err(out,cap,address_of(msg[0]),31u64); }
 if (status == 3) { array<u8,36> msg="missing actual task function address"; return copy_task_err(out,cap,address_of(msg[0]),36u64); }
 if (status == 4) { array<u8,30> msg="missing task start result type"; return copy_task_err(out,cap,address_of(msg[0]),30u64); }
 if (status == 11) { array<u8,37> msg="missing result for task return source"; return copy_task_err(out,cap,address_of(msg[0]),37u64); }
 if (status == 12) { array<u8,35> msg="missing task input completion field"; return copy_task_err(out,cap,address_of(msg[0]),35u64); }
 if (status == 13) { array<u8,21> msg="missing task argument"; return copy_task_err(out,cap,address_of(msg[0]),21u64); }
 if (status == 14) { array<u8,50> msg="task reference needs the original position address"; return copy_task_err(out,cap,address_of(msg[0]),50u64); }
 if (status == 15) { array<u8,53> msg="task input layout differs from the ordinary parameter"; return copy_task_err(out,cap,address_of(msg[0]),53u64); }
 if (status == 16) { array<u8,20> msg="unused task argument"; return copy_task_err(out,cap,address_of(msg[0]),20u64); }
 return 0u64;
}

extern "C" EntryProduct view_entry(usize owner) on cpu {
 let body=unsafe_position<EntryBody>(unsafe_address(owner));
 return EntryProduct(Span(body.code.storage.data,body.code.count,size_of<EntryInstruction>()),
     Span(body.registers.storage.data,body.registers.count,size_of<u8>()),entry_ids(body.ids,0u64,6u64),body.parameter);
}
