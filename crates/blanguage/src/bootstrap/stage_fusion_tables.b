module bootstrap.stage_fusion_tables;
import bootstrap.stage_fusion_state;
import bootstrap.ir_dataflow;
import bootstrap.ir_rewrite;
import codec.ir_dataflow;
import codec.ir_origin_store;
import bootstrap.names;

struct VfExpressionEntry {
    VfExpression key;
    u64 arguments;
    u64 hash;
    u64 next;
    u64 result;
};

address vf_word(u64 base,u64 index) on cpu {
    return unsafe_address(base+index*size_of<u64>());
}

address vf_expression_entry(VfRows entries,u64 index) on cpu {
    return unsafe_address(entries.data+index*size_of<VfExpressionEntry>());
}

u64 vf_hash_word(u64 hash,u64 word) on cpu {
    u64 mixed=(hash ^ word)*1099511628211u64;
    return mixed ^ (mixed >> 32u64);
}

u64 vf_expression_hash(VfExpression key,u64 arguments) on cpu {
    u64 hash=vf_hash_word(14695981039346656037u64,(u64(key.kind)<<32u64)|u64(key.operation));
    hash=vf_hash_word(hash,key.first);
    hash=vf_hash_word(hash,key.second);
    hash=vf_hash_word(hash,key.third);
    hash=vf_hash_word(hash,key.count);
    u64 index=0u64;
    while(index<key.count){
        hash=vf_hash_word(hash,unsafe_position<u64>(vf_word(arguments,index)));
        index+=1u64;
    }
    return hash;
}

bool vf_same_expression(VfExpression left,VfExpression right,u64 stored,u64 input) on cpu {
    if(left.kind!=right.kind || left.operation!=right.operation || left.first!=right.first ||
        left.second!=right.second || left.third!=right.third || left.count!=right.count){return false;}
    u64 index=0u64;
    while(index<left.count){
        if(unsafe_position<u64>(vf_word(stored,index))!=unsafe_position<u64>(vf_word(input,index))){return false;}
        index+=1u64;
    }
    return true;
}

address vf_expression_bucket(VfRows buckets,u64 hash) on cpu {
    return vf_word(buckets.data,hash & (buckets.count-1u64));
}

void vf_grow_expressions(inout VfExpressions table) on cpu {
    u64 count=table.buckets.count==0u64 ? 8u64 : table.buckets.count*2u64;
    vf_reserve(table.buckets,count,size_of<u64>());
    table.buckets.count=count;
    u64 index=0u64;
    while(index<count){unsafe_position<u64>(vf_word(table.buckets.data,index))=0u64;index+=1u64;}
    index=0u64;
    // Insertion order keeps each bucket newest-first for lexical rollback.
    while(index<table.entries.count){
        address entry=vf_expression_entry(table.entries,index);
        address bucket=vf_expression_bucket(table.buckets,unsafe_position<VfExpressionEntry>(entry).hash);
        unsafe_position<VfExpressionEntry>(entry).next=unsafe_position<u64>(bucket);
        unsafe_position<u64>(bucket)=index+1u64;
        index+=1u64;
    }
}

VfOptional vf_expression(address state,VfExpression key,u64 arguments,u64 result) on cpu {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    u64 hash=vf_expression_hash(key,arguments);
    if(table.buckets.count!=0u64){
        u64 next=unsafe_position<u64>(vf_expression_bucket(table.buckets,hash));
        while(next!=0u64){
            VfExpressionEntry entry=unsafe_position<VfExpressionEntry>(vf_expression_entry(table.entries,next-1u64));
            if(entry.hash==hash && vf_same_expression(entry.key,key,address_bits(vf_word(table.arguments.data,entry.arguments)),arguments)){
                return VfOptional(entry.result,1);
            }
            next=entry.next;
        }
    }
    if(table.entries.count==table.buckets.count){vf_grow_expressions(table);}
    u64 start=table.arguments.count;
    vf_reserve(table.arguments,start+key.count,size_of<u64>());
    u64 index=0u64;
    while(index<key.count){
        unsafe_position<u64>(vf_word(table.arguments.data,start+index))=unsafe_position<u64>(vf_word(arguments,index));
        index+=1u64;
    }
    table.arguments.count=start+key.count;
    vf_reserve(table.entries,table.entries.count+1u64,size_of<VfExpressionEntry>());
    address bucket=vf_expression_bucket(table.buckets,hash);
    unsafe_position<VfExpressionEntry>(vf_expression_entry(table.entries,table.entries.count))=
        VfExpressionEntry(key,start,hash,unsafe_position<u64>(bucket),result);
    table.entries.count+=1u64;
    unsafe_position<u64>(bucket)=table.entries.count;
    unsafe_position<VfExpressions>(state)=table;
    return VfOptional(0u64,0);
}

VfExpressionMark vf_mark_expressions(address state) on cpu {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    return VfExpressionMark(table.entries.count,table.arguments.count);
}

void vf_rewind_expressions(address state,VfExpressionMark mark) on cpu {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    while(table.entries.count>mark.entries){
        table.entries.count-=1u64;
        VfExpressionEntry entry=unsafe_position<VfExpressionEntry>(vf_expression_entry(table.entries,table.entries.count));
        unsafe_position<u64>(vf_expression_bucket(table.buckets,entry.hash))=entry.next;
    }
    table.arguments.count=mark.arguments;
    unsafe_position<VfExpressions>(state)=table;
}

void vf_release_expressions(address state) on cpu {
    VfExpressions table=unsafe_position<VfExpressions>(state);
    vf_release(table.entries);
    vf_release(table.arguments);
    vf_release(table.buckets);
}

address vf_division_entry(VfRows table,u64 index) on cpu {
    return unsafe_address(table.data+index*size_of<VfDivisionEntry>());
}

u64 vf_division_lower(VfRows table,u64 source,u64 kind,u64 divisor) on cpu {
    u64 start=0u64;
    u64 end=table.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        VfDivisionEntry entry=unsafe_position<VfDivisionEntry>(vf_division_entry(table,middle));
        bool before=entry.source<source || (entry.source==source &&
            (entry.kind<kind || (entry.kind==kind && entry.divisor<divisor)));
        if(before){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

VfDivision vf_take_division(inout VfRows table,u64 at,u64 source,u64 kind,u64 divisor) on cpu {
    if(at<table.count){
        VfDivisionEntry entry=unsafe_position<VfDivisionEntry>(vf_division_entry(table,at));
        if(entry.source==source && entry.kind==kind && entry.divisor==divisor){
            table.count-=1u64;
            u64 index=at;
            while(index<table.count){
                unsafe_position<VfDivisionEntry>(vf_division_entry(table,index))=
                    unsafe_position<VfDivisionEntry>(vf_division_entry(table,index+1u64));
                index+=1u64;
            }
            return entry.value;
        }
    }
    return VfDivision(0u64,0u64,0u64,0);
}

void vf_insert_division(inout VfRows table,u64 at,VfDivisionEntry entry) on cpu {
    vf_reserve(table,table.count+1u64,size_of<VfDivisionEntry>());
    u64 index=table.count;
    while(index>at){
        unsafe_position<VfDivisionEntry>(vf_division_entry(table,index))=
            unsafe_position<VfDivisionEntry>(vf_division_entry(table,index-1u64));
        index-=1u64;
    }
    unsafe_position<VfDivisionEntry>(vf_division_entry(table,at))=entry;
    table.count+=1u64;
}

struct VfOriginHead { u64 result; u32 kind; u32 pending; };

struct VfOriginOrder { VfRows facts; u64 stride; };

address vf_origin_fact(VfRows facts,u64 ordinal,u64 stride) on cpu {
    return unsafe_address(facts.data+ordinal*stride);
}

address vf_ordered_origin(VfOriginBook book,u64 index,u64 stride) on cpu {
    u64 ordinal=unsafe_position<u64>(vf_word(book.order.data,index));
    return vf_origin_fact(book.facts,ordinal,stride);
}

void vf_note_origin(address state,u64 result,address instruction,VfReuse reuse,VfHost host) on cpu
 requires nonzero(host.capture_origin) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    u64 ordinal=book.order.count;
    u64 count=ordinal+1u64;
    vf_reserve(book.order,count,size_of<u64>());
    vf_reserve(book.facts,count,host.origin_stride);
    host.capture_origin(vf_origin_fact(book.facts,ordinal,host.origin_stride),result,instruction,reuse);
    unsafe_position<u64>(vf_word(book.order.data,ordinal))=ordinal;
    book.order.count=count;
    book.facts.count=count;
    unsafe_position<VfOriginBook>(state)=book;
}

extern "C" bool vf_origin_before(address left,address right,address context) on cpu {
    VfOriginOrder order=unsafe_position<VfOriginOrder>(context);
    u64 a=unsafe_position<u64>(left);
    u64 b=unsafe_position<u64>(right);
    u64 x=unsafe_position<VfOriginHead>(vf_origin_fact(order.facts,a,order.stride)).result;
    u64 y=unsafe_position<VfOriginHead>(vf_origin_fact(order.facts,b,order.stride)).result;
    return x<y || (x==y && a<b);
}

void vf_order_origins(address state,u64 stride) on cpu {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    VfOriginOrder input=VfOriginOrder(book.facts,stride);
    sort_rows<u64>(unsafe_address(book.order.data),book.order.count,address_of(input),c_function(vf_origin_before));
}

u64 vf_origin_lower(VfOriginBook book,u64 result,u64 stride) on cpu {
    u64 start=0u64;
    u64 end=book.order.count;
    while(start<end){
        u64 middle=start+(end-start)/2u64;
        address fact=vf_ordered_origin(book,middle,stride);
        if(unsafe_position<VfOriginHead>(fact).result<result){start=middle+1u64;}
        else{end=middle;}
    }
    return start;
}

u32 vf_collect_origins(address state,u64 result,VfResultLocation location,u64 stride,VfOriginWriter writer) on cpu {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    u64 at=vf_origin_lower(book,result,stride);
    u32 kinds=0;
    while(at<book.order.count){
        address fact=vf_ordered_origin(book,at,stride);
        VfOriginHead head=unsafe_position<VfOriginHead>(fact);
        if(head.result!=result || head.pending==0){break;}
        kinds|=u32(1)<<head.kind;
        origin_collect_reuse(writer.sink,fact,location.index,location.count,u32(location.role));
        unsafe_position<VfOriginHead>(fact).pending=0;
        book.facts.count-=1u64;
        at+=1u64;
    }
    if(kinds!=0){unsafe_position<VfOriginBook>(state).facts.count=book.facts.count;}
    return kinds;
}

struct VfOriginBlockFrame { RewriteSpan code; u64 index; };

bool vf_retain_origin_block(RewriteSpan code,address state,Host read,RewriteHost write,u64 stride,VfOriginWriter writer) on cpu
    requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.attach) {
    VfRows stack=vf_empty_rows();
    vf_reserve(stack,1u64,size_of<VfOriginBlockFrame>());
    unsafe_position<VfOriginBlockFrame>(unsafe_address(stack.data))=VfOriginBlockFrame(code,0u64);
    stack.count=1u64;
    bool more=true;
    while(stack.count!=0u64){
        address top=unsafe_address(stack.data+(stack.count-1u64)*size_of<VfOriginBlockFrame>());
        VfOriginBlockFrame frame=unsafe_position<VfOriginBlockFrame>(top);
        if(frame.index>=frame.code.count){
            stack.count-=1u64;
            continue;
        }
        address inst=unsafe_address(address_bits(frame.code.data)+frame.index*frame.code.stride);
        unsafe_position<VfOriginBlockFrame>(top).index=frame.index+1u64;
        View value=read.inspect(Node(inst,N_INSTRUCTION));
        OriginResults results=origin_results(value,read);
        u64 at=0u64;
        u32 kinds=0;
        while(at<results.count){
            OriginResult result=next_origin_result(results);
            kinds|=vf_collect_origins(state,result.reg,VfResultLocation(at,results.count,result.role),stride,writer);
            at+=1u64;
        }
        if(kinds!=0){
            if((kinds&1)!=0){writer.attach(writer.sink,inst,VfReuseKind::Expression);}
            if((kinds&2)!=0){writer.attach(writer.sink,inst,VfReuseKind::LocalRead);}
            if((kinds&4)!=0){writer.attach(writer.sink,inst,VfReuseKind::IndexedStoreRead);}
            if((kinds&8)!=0){writer.attach(writer.sink,inst,VfReuseKind::IndexedRead);}
            if(unsafe_position<VfOriginBook>(state).facts.count==0u64){more=false;break;}
        }
        if(value.tag==OP_SCOPE || value.tag==OP_BRANCH || value.tag==OP_LOOP_VALUE){
            RewriteView children=write.inspect(RewriteNode(inst,N_INSTRUCTION));
            if(children.second.count!=0u64){
                u64 next=stack.count;
                vf_reserve(stack,next+1u64,size_of<VfOriginBlockFrame>());
                unsafe_position<VfOriginBlockFrame>(unsafe_address(stack.data+next*size_of<VfOriginBlockFrame>()))=VfOriginBlockFrame(children.second,0u64);
                stack.count=next+1u64;
            }
            if(children.first.count!=0u64){
                u64 next=stack.count;
                vf_reserve(stack,next+1u64,size_of<VfOriginBlockFrame>());
                unsafe_position<VfOriginBlockFrame>(unsafe_address(stack.data+next*size_of<VfOriginBlockFrame>()))=VfOriginBlockFrame(children.first,0u64);
                stack.count=next+1u64;
            }
        }
    }
    vf_release(stack);
    return more;
}

void value_retain_origins(RewriteSpan code,address state,Host read,RewriteHost write,
    u64 stride,VfOriginWriter writer) on cpu requires nonzero(read.inspect) requires nonzero(write.inspect)
    requires nonzero(writer.attach) {
    if(unsafe_position<VfOriginBook>(state).facts.count!=0u64){
        vf_order_origins(state,stride);
        vf_retain_origin_block(code,state,read,write,stride,writer);
    }
}

bool value_take_input_origins(address state,u64 result,address reads,u64 stride,
    cfn<void,address> discard) on cpu requires nonzero(discard) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    u64 at=vf_origin_lower(book,result,stride);
    bool accepted=false;
    while(at<book.order.count){
        address fact=vf_ordered_origin(book,at,stride);
        VfOriginHead head=unsafe_position<VfOriginHead>(fact);
        if(head.result!=result || head.pending==0){break;}
        if(head.kind==u32(VfReuseKind::LocalRead)){origin_append_input_read(reads,fact);accepted=true;}
        else{discard(fact);}
        unsafe_position<VfOriginHead>(fact).pending=0;
        book.facts.count-=1u64;
        at+=1u64;
    }
    unsafe_position<VfOriginBook>(state).facts.count=book.facts.count;
    return accepted;
}

void value_release_origins(address state,u64 stride,cfn<void,address> discard) on cpu
 requires nonzero(discard) {
    VfOriginBook book=unsafe_position<VfOriginBook>(state);
    if(book.facts.count!=0u64){
        u64 ordinal=0u64;
        while(ordinal<book.order.count){
            address fact=vf_origin_fact(book.facts,ordinal,stride);
            if(unsafe_position<VfOriginHead>(fact).pending!=0){discard(fact);}
            ordinal+=1u64;
        }
    }
    vf_release(book.order);
    vf_release(book.facts);
}

VfExpression value_expression(View node,Span registers,Host host) on cpu
    requires nonzero(host.inspect) {
    u32 kind=node.tag;
    if(kind==OP_CONSTANT){return VfExpression(1,u32(node.c),node.b,0u64,0u64,0u64);}
    if(kind==OP_INDEX_VALUE){return VfExpression(2,0,0u64,0u64,0u64,0u64);}
    if(kind==OP_UNIFORM){return VfExpression(3,0,node.b,0u64,0u64,0u64);}
    if(kind==OP_BUFFER_STRIDE){return VfExpression(4,0,node.b,0u64,0u64,0u64);}
    if(kind==OP_UNARY){return VfExpression(5,u32(node.c),node.b,u64(register_scalar(registers,node.a,host)),0u64,0u64);}
    if(kind==OP_BINARY){return VfExpression(6,host.inspect(node.right).tag,node.b,node.c,0u64,0u64);}
    if(kind==OP_CAST){return VfExpression(7,register_scalar(registers,node.a,host),node.b,0u64,0u64,0u64);}
    if(kind==OP_MATH){return VfExpression(8,u32(node.b),0u64,0u64,0u64,node.first.count);}
    if(kind==OP_SELECT_VALUE){return VfExpression(9,0,node.b,node.c,node.d,0u64);}
    return VfExpression(0,0,0u64,0u64,0u64,0u64);
}

void vf_read_input_origins(address book,RewriteSpan roots,bool reduction,u32 role,u64 stride,
    cfn<void,address> discard,address inputs) on cpu
    requires nonzero(discard) {
    OriginRows reads=OriginRows(address(),0u64,0u64);
    address reads_ptr=address_of(reads);
    u64 index=0u64;
    while(index<roots.count){
        u64 reg=unsafe_position<u64>(unsafe_address(address_bits(roots.data)+index*roots.stride));
        if(value_take_input_origins(book,reg,reads_ptr,stride,discard)){
            if(reduction){origin_finish_reduction_input(reads_ptr,inputs,role,index);}
            else{origin_finish_value_input(reads_ptr,inputs,index);}
        }
        index+=1u64;
    }
}
