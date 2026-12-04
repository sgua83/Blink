module bootstrap.task_lower;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;

extern "C" address calloc(usize count,usize bytes) on cpu from "ucrtbase.dll";
extern "C" address malloc(usize bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address data) on cpu from "ucrtbase.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";
extern "C" address memcpy(address destination,address source,usize bytes) on cpu from "ucrtbase.dll";
extern "C" i32 memcmp(address first,address second,usize bytes) on cpu from "ucrtbase.dll";

const usize NO_REGISTER=18446744073709551615u64;
const usize WORKER_ARGUMENT=2u64;
const usize RETAINED_ARGUMENTS=4u64;
const usize START_TYPE_OFFSET=2u64;

address advance(address data,usize size) on cpu {
    return unsafe_address(address_bits(data)+size);
}

address allocate(usize bytes) on cpu {
    address data=malloc(bytes);
    if(data==address()){abort();}
    return data;
}

void copy_text(address destination,TaskText source) on cpu {
    if(source.count!=0u64){memcpy(destination,source.data,source.count);}
}

TaskText join(TaskText first,TaskText second) on cpu {
    address bytes=allocate(first.count+second.count);
    copy_text(bytes,first);
    copy_text(advance(bytes,first.count),second);
    return TaskText(bytes,first.count+second.count);
}

TaskText numbered(TaskText prefix,TaskText mode,usize number,TaskText tail) on cpu {
    array<u8,20> digits=array<u8,20>(u8(0));
    u32 at=19;
    usize remaining=number;
    for(index in 0..20){
        at=19-index;
        digits[at]=u8(48u64+remaining%10u64);
        remaining/=10u64;
        if(remaining==0u64){break;}
    }
    usize digit_count=20u64-u64(at);
    usize stem=prefix.count+mode.count;
    usize length=stem+digit_count+tail.count;
    address bytes=allocate(length);
    copy_text(bytes,prefix);
    copy_text(advance(bytes,prefix.count),mode);
    copy_text(advance(bytes,stem),TaskText(advance(address_of(digits[0]),u64(at)),digit_count));
    copy_text(advance(bytes,stem+digit_count),tail);
    return TaskText(bytes,length);
}

bool is_start(TaskText target) on cpu {
    array<u8,16> spelling_bytes="blink_task_start";
    TaskText spelling=TaskText(address_of(spelling_bytes[0]),16u64);
    return target.count==spelling.count && memcmp(target.data,spelling.data,spelling.count)==0;
}

extern "C" u32 bind(address context,u32 root,usize functions,TaskText prefix,BindHost host) on cpu
    requires nonzero(host.root) requires nonzero(host.function) {
    array<u8,11> suffix="_task_start";
    TaskText symbol=join(prefix,TaskText(address_of(suffix[0]),11u64));
    u32 status=root==0 ? 0 : host.root(context,symbol);
    usize index=0u64;
    while(status==0 && index<functions) {
        status=host.function(context,index,symbol);
        index+=1u64;
    }
    free(symbol.data);
    return status;
}

struct AddressRow { TaskText name; usize next; u32 requested; };
struct AddressScan { address rows; usize registers; usize first; u32 found; };

address row_at(address rows,usize index) on cpu {
    return advance(rows,index*size_of<AddressRow>());
}

void open_rows(inout AddressScan scan) on cpu {
    if(scan.rows==address()) {
        scan.rows=calloc(scan.registers,size_of<AddressRow>());
        if(scan.rows==address()){abort();}
    }
}

void request(inout AddressScan scan,usize index) on cpu {
    if(index==NO_REGISTER){return;}
    open_rows(scan);
    address storage=row_at(scan.rows,index);
    AddressRow row=unsafe_position<AddressRow>(storage);
    if(row.requested==0){
        row.next=scan.first;
        row.requested=1;
        unsafe_position<AddressRow>(storage)=row;
        scan.first=index+1u64;
    }
}

void scan_starts(Span code,inout AddressScan scan,u32 rewrite,ScanHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.definition) requires nonzero(host.call) {
    usize index=0u64;
    while(index<code.count){
        address at=advance(code.data,index*code.stride);
        View inst=host.ir.inspect(Node(at,0));
        if(inst.tag==OP_FUNCTION_ADDRESS && host.ir.inspect(inst.left).tag==1){
            AddressDefinition definition=host.definition(at);
            open_rows(scan);
            address storage=row_at(scan.rows,definition.index);
            AddressRow row=unsafe_position<AddressRow>(storage);
            row.name=definition.name;
            unsafe_position<AddressRow>(storage)=row;
        }else if(inst.tag==OP_INVOKE && rewrite!=0){
            CallSite call=host.call(at);
            if(is_start(call.target)){
                scan.found=1;
                request(scan,call.worker);
                request(scan,call.selector);
            }
        }else if(inst.tag==OP_SCOPE){
            scan_starts(inst.first,scan,rewrite,host);
        }else if(inst.tag==OP_CLEANUP){
            // Cleanup contributes address producers without owning a rewrite body.
            scan_starts(inst.first,scan,0,host);
        }else if(inst.tag==OP_BRANCH || inst.tag==OP_LOOP_VALUE){
            scan_starts(inst.first,scan,rewrite,host);
            scan_starts(inst.second,scan,rewrite,host);
        }
        index+=1u64;
    }
}

extern "C" AddressBook collect_addresses(Span code,usize registers,ScanHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.definition) requires nonzero(host.call) {
    AddressScan scan=AddressScan(address(),registers,0u64,0);
    scan_starts(code,scan,1,host);
    if(scan.found==0){
        free(scan.rows);
        return AddressBook(address(),address(),0);
    }

    // Own the requested names before lowering can move their original IR.
    usize size=0u64;
    usize slot=scan.first;
    while(slot!=0u64){
        AddressRow row=unsafe_position<AddressRow>(row_at(scan.rows,slot-1u64));
        if(row.name.data!=address()){size+=row.name.count+1u64;}
        slot=row.next;
    }
    address names=address();
    if(size!=0u64){names=allocate(size);}
    address next=names;
    slot=scan.first;
    while(slot!=0u64){
        address storage=row_at(scan.rows,slot-1u64);
        AddressRow row=unsafe_position<AddressRow>(storage);
        if(row.name.data!=address()){
            copy_text(next,row.name);
            row.name.data=next;
            next=advance(next,row.name.count+1u64);
            unsafe_position<AddressRow>(storage)=row;
        }
        slot=row.next;
    }
    return AddressBook(scan.rows,names,1);
}

extern "C" void release_addresses(AddressBook book) on cpu {
    free(book.names);
    free(book.rows);
}

TaskText lookup(AddressBook book,usize index) on cpu {
    if(index==NO_REGISTER){return TaskText(address(),0u64);}
    AddressRow row=unsafe_position<AddressRow>(row_at(book.rows,index));
    return row.name;
}

u32 reject(address context,StartError error,RewriteHost host) on cpu requires nonzero(host.error) {
    host.error(context,error);
    return 1;
}

u32 bind_start(address block,usize instruction,address context,CallSite call,AddressBook book,RewriteHost host) on cpu
    requires nonzero(host.count) requires nonzero(host.matches) requires nonzero(host.create)
    requires nonzero(host.error) requires nonzero(host.start) {
    if(call.input==address()){return reject(context,StartError::Input,host);}
    if(call.worker==NO_REGISTER){return reject(context,StartError::Worker,host);}
    TaskText worker=lookup(book,call.worker);
    if(worker.data==address()){return reject(context,StartError::Address,host);}
    if(call.result==address()){return reject(context,StartError::Result,host);}
    TaskKey key=TaskKey(worker,call.input,call.result,lookup(book,call.selector));
    usize count=host.count(context);
    usize index=0u64;
    while(index<count && host.matches(context,index,key,START_TYPE_OFFSET)==0){index+=1u64;}
    if(index==count){
        array<u8,5> marker="@task";
        TaskText name=numbered(worker,TaskText(address_of(marker[0]),5u64),index,TaskText(address(),0u64));
        u32 status=host.create(context,key,name);
        free(name.data);
        if(status!=0){return status;}
    }
    return host.start(context,block,instruction,BoundStart(index,WORKER_ARGUMENT,RETAINED_ARGUMENTS));
}

extern "C" u32 rewrite_block(address block,usize count,address context,AddressBook book,RewriteHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(host.call)
    requires nonzero(host.count) requires nonzero(host.matches) requires nonzero(host.create)
    requires nonzero(host.error) requires nonzero(host.start) {
    usize index=0u64;
    while(index<count){
        Instruction inst=host.inspect(block,index);
        if(inst.kind==Kind::Call){
            CallSite call=host.call(inst.first);
            if(is_start(call.target) && bind_start(block,index,context,call,book,host)!=0){return 1;}
        }else if(inst.kind==Kind::Scope || inst.kind==Kind::Pair){
            if(host.child(context,inst.first)!=0){return 1;}
            if(inst.kind==Kind::Pair && host.child(context,inst.second)!=0){return 1;}
        }
        index+=1u64;
    }
    return 0;
}

extern "C" void bind_positions(address context,usize fields,usize parameters,usize first,TaskText prefix,PositionHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.field) requires nonzero(host.publish) {
    usize field=0u64;
    usize parameter=0u64;
    usize position=first;
    while(field<fields && parameter<parameters){
        BindingParameter kind=host.parameter(context,parameter);
        if(kind!=BindingParameter::Frame){
            if(kind!=BindingParameter::Value){
                TaskText original=host.field(context,field);
                if(original.count>=prefix.count && memcmp(original.data,prefix.data,prefix.count)==0){
                    usize split=prefix.count;
                    while(split<original.count && unsafe_position<u8>(advance(original.data,split))!=u8(58)){split+=1u64;}
                    TaskText tail=TaskText(advance(original.data,split),original.count-split);
                    array<u8,6> inout_mode="inout:";
                    array<u8,6> write_mode="write:";
                    TaskText mode=kind==BindingParameter::InOut
                        ? TaskText(address_of(inout_mode[0]),6u64)
                        : TaskText(address_of(write_mode[0]),6u64);
                    TaskText name=numbered(prefix,mode,position,tail);
                    host.publish(context,field,parameter,name);
                    free(name.data);
                    position+=1u64;
                }
            }
            field+=1u64;
        }
        parameter+=1u64;
    }
}

extern "C" EntryStatus emit_entry(address context,EntrySpec spec,EntryHost host) on cpu
 requires nonzero(host.parameter) requires nonzero(host.field) requires nonzero(host.valid)
 requires nonzero(host.pointer) requires nonzero(host.reference) requires nonzero(host.load_value)
 requires nonzero(host.value) requires nonzero(host.call) requires nonzero(host.raise_error)
 requires nonzero(host.store) requires nonzero(host.selector) {
 usize index=0u64;
 usize argument=0u64;
 while(index<spec.parameters){
  EntryParameter parameter=host.parameter(context,index);
  if(parameter.role==Role::ReturnSource){
   if(spec.has_result==0){return EntryStatus::MissingResult;}
   host.reference(context,index,parameter.role,EntryAddress(4u64,5u64),spec.result_bytes);
  }else if(parameter.role==Role::Frame){
   if(parameter.size!=0){host.value(context,index,0u64,2u64);}
  }else{
   if(argument==spec.fields){
    return parameter.role==Role::Completion ? EntryStatus::MissingCompletion : EntryStatus::MissingArgument;
   }
   EntryField field=host.field(context,argument);
   argument+=1u64;
   if(parameter.role==Role::Completion){
    host.reference(context,index,parameter.role,EntryAddress(field.buffer,field.buffer+1u64),field.offset);
   }else if(parameter.reference!=0){
    if(host.valid(context,index,field.ty,parameter.reference)==0){return EntryStatus::BadAddress;}
    EntryAddress pointer=host.pointer(context,field);
    host.reference(context,index,parameter.role,pointer,0);
   }else{
    if(host.valid(context,index,field.ty,0)==0){return EntryStatus::BadType;}
    usize first=0u64;
    if(parameter.components!=0u64){
     first=host.load_value(context,index,0u64,field);
     usize part=1u64;
     while(part<parameter.components){
      host.load_value(context,index,part,field);
      part+=1u64;
     }
    }
    if(parameter.size!=0){host.value(context,index,first,parameter.components);}
   }
  }
  index+=1u64;
 }
 if(argument<spec.fields){return EntryStatus::Unused;}
 EntryCall call=host.call(context,spec.fallible);
 if(spec.fallible!=0){host.raise_error(context,call.error);}
 usize part=0u64;
 while(part<spec.results){
  host.store(context,part,call.result+part);
  part+=1u64;
 }
 if(spec.selector!=0){host.selector(context);}
 return EntryStatus::Complete;
}
