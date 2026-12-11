module bootstrap.ir_return_alias;
import codec.ir_dataflow;
import bootstrap.ir_dataflow;

// Running queries refer to the original unit, never to copied function names.
struct AliasHost {
    Host ir; address module;
    cfn<ReturnAliasCall,address,address,address> call;
    cfn<Span,address,usize> arguments;
    cfn<u32,address,address> origin;
    cfn<u32,address,usize,usize> compiled;
};
struct ReturnAliasPath { address unit; usize value; usize input; address parent; };
struct ReturnAliasBody { address unit; Span code; Span registers; };
struct ReturnAliasProducer { u32 kind; usize first; usize second; Node call; };
enum LocalAlias:u32 { NoStore=0; Reject=1; Same=2; };

ReturnAliasProducer return_alias_producer(Span code, usize value, Host host) on cpu
 requires nonzero(host.inspect) {
    usize index=0u64;
    while(index<code.count){
        View step=host.inspect(node_at(code,index,N_INSTRUCTION));
        u32 kind=step.tag;
        if((kind==OP_LOAD_LOCAL || kind==OP_CAST) && step.a==value){
            return ReturnAliasProducer(kind,step.b,0u64,empty_node());
        }
        if(kind==OP_SELECT_VALUE && step.a==value){
            return ReturnAliasProducer(kind,step.c,step.d,empty_node());
        }
        if(kind==OP_INVOKE){
            usize component=0u64;
            while(component<step.first.count){
                if(word_at(step.first,component)==value){
                    return ReturnAliasProducer(kind,component,0u64,step.left);
                }
                component+=1u64;
            }
        }
        if(kind==OP_SCOPE || kind==OP_CLEANUP || kind==OP_BRANCH || kind==OP_LOOP_VALUE){
            ReturnAliasProducer child=return_alias_producer(step.first,value,host);
            if(child.kind!=0){return child;}
        }
        if(kind==OP_BRANCH || kind==OP_LOOP_VALUE){
            ReturnAliasProducer child=return_alias_producer(step.second,value,host);
            if(child.kind!=0){return child;}
        }
        index+=1u64;
    }
    return ReturnAliasProducer(0,0u64,0u64,empty_node());
}

LocalAlias return_alias_local(Span code, ReturnAliasBody body, usize slot, usize input,
 address active, AliasHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.arguments)
 requires nonzero(host.origin) requires nonzero(host.compiled) {
    LocalAlias state=LocalAlias::NoStore;
    usize index=0u64;
    while(index<code.count){
        View step=host.ir.inspect(node_at(code,index,N_INSTRUCTION));
        u32 kind=step.tag;
        if(kind==OP_STORE_LOCAL && step.a==slot){
            if(!return_alias_value(body,step.b,input,active,host)){return LocalAlias::Reject;}
            state=LocalAlias::Same;
        }else{
            Locals writes=view_locals(step,1,host.ir);
            Word written=next_local(writes,host.ir);
            while(written.present!=0){
                if(written.value==slot){return LocalAlias::Reject;}
                written=next_local(writes,host.ir);
            }
        }
        if(kind==OP_SCOPE || kind==OP_CLEANUP || kind==OP_BRANCH || kind==OP_LOOP_VALUE){
            LocalAlias child=return_alias_local(step.first,body,slot,input,active,host);
            if(child==LocalAlias::Reject){return child;}
            if(child==LocalAlias::Same){state=child;}
        }
        if(kind==OP_BRANCH || kind==OP_LOOP_VALUE){
            LocalAlias child=return_alias_local(step.second,body,slot,input,active,host);
            if(child==LocalAlias::Reject){return child;}
            if(child==LocalAlias::Same){state=child;}
        }
        index+=1u64;
    }
    return state;
}

bool return_alias_output(ReturnAliasFunction function, usize component, usize input,
 address active, AliasHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.arguments)
 requires nonzero(host.origin) requires nonzero(host.compiled) {
    if(address_bits(function.body.data)==0u64){
        return host.compiled(function.unit,component,input)!=0;
    }
    View code=host.ir.inspect(function.body);
    Span outputs=host.ir.inspect(code.right).first;
    Span inputs=host.ir.inspect(code.left).first;
    if(component>=outputs.count || input>=inputs.count){return false;}
    ReturnAliasBody body=ReturnAliasBody(function.unit,code.first,code.second);
    return return_alias_value(body,word_at(outputs,component),word_at(inputs,input),active,host);
}

bool return_alias_value(ReturnAliasBody body, usize value, usize input, address active,
 AliasHost host) on cpu
 requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.arguments)
 requires nonzero(host.origin) requires nonzero(host.compiled) {
    if(value==input){return true;}
    u32 input_type=host.ir.inspect(node_at(body.registers,input,N_SCALAR)).tag;
    if(host.ir.inspect(node_at(body.registers,value,N_SCALAR)).tag!=input_type){return false;}
    address previous=active;
    while(address_bits(previous)!=0u64){
        ReturnAliasPath path=unsafe_position<ReturnAliasPath>(previous);
        if(address_bits(path.unit)==address_bits(body.unit) && path.value==value && path.input==input){return true;}
        previous=path.parent;
    }
    ReturnAliasPath path=ReturnAliasPath(body.unit,value,input,active);
    address next=address_of(path);
    ReturnAliasProducer producer=return_alias_producer(body.code,value,host.ir);
    if(producer.kind==OP_CAST){
        return return_alias_value(body,producer.first,input,next,host);
    }
    if(producer.kind==OP_SELECT_VALUE){
        return return_alias_value(body,producer.first,input,next,host)
            && return_alias_value(body,producer.second,input,next,host);
    }
    if(producer.kind==OP_LOAD_LOCAL){
        return return_alias_local(body.code,body,producer.first,input,next,host)==LocalAlias::Same;
    }
    if(producer.kind==OP_INVOKE){
        ReturnAliasCall invocation=host.call(host.module,body.unit,producer.call.data);
        usize parameter=0u64;
        while(parameter<invocation.parameters){
            Span origins=host.arguments(invocation.bindings,parameter);
            usize index=0u64;
            while(index<origins.count){
                address position=unsafe_address(address_bits(origins.data)+u64(index)*u64(origins.stride));
                usize origin_value=0u64;
                if(host.origin(position,address_of(origin_value))!=0 && return_alias_value(body,origin_value,input,next,host)){
                    if(return_alias_output(invocation.function,producer.first,parameter,next,host)){return true;}
                    break;
                }
                index+=1u64;
            }
            parameter+=1u64;
        }
    }
    return false;
}

extern "C" void returned_input_aliases(ReturnAliasFunction function,
 Host ir, address module,
 cfn<ReturnAliasCall,address,address,address> call,
 cfn<Span,address,usize> arguments,
 cfn<u32,address,address> origin,
 cfn<u32,address,usize,usize> compiled,
 address result, cfn<void,address,usize,usize> emit) on cpu
 requires nonzero(ir.inspect) requires nonzero(call) requires nonzero(arguments)
 requires nonzero(origin) requires nonzero(compiled) requires nonzero(emit) {
    AliasHost host=AliasHost(ir,module,call,arguments,origin,compiled);
    View code=host.ir.inspect(function.body);
    Span inputs=host.ir.inspect(code.left).first;
    Span outputs=host.ir.inspect(code.right).first;
    ReturnAliasBody body=ReturnAliasBody(function.unit,code.first,code.second);
    usize component=0u64;
    while(component<outputs.count){
        usize input=0u64;
        while(input<inputs.count){
            if(return_alias_value(body,word_at(outputs,component),word_at(inputs,input),unsafe_address(0u64),host)){
                emit(result,component,input);
            }
            input+=1u64;
        }
        component+=1u64;
    }
}

