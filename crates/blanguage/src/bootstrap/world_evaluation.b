module bootstrap.world_evaluation;

void push_frame(address top, address frame, address output) on cpu {
    unsafe_position<EvaluationLink>(frame)=EvaluationLink(unsafe_position<address>(top),output);
    unsafe_position<address>(top)=frame;
}

address take_frame(address top) on cpu {
    let frame=unsafe_position<address>(top);
    unsafe_position<address>(top)=unsafe_position<EvaluationLink>(frame).parent;
    return frame;
}

extern "C" void enter_pending(address top,address pending,address output) on cpu {
    let frame=unsafe_position<address>(pending);
    if(frame!=address()){
        unsafe_position<address>(pending)=address();
        push_frame(top,frame,output);
    }
}

extern "C" void discard_pending(address frame,cfn<void,address> release) on cpu
    requires nonzero(release) {
    if(frame!=address()){release(frame);}
}

extern "C" void run(address top,address root,address output,address context,
    cfn<u32,address,address,address> poll,cfn<void,address> release) on cpu
    requires nonzero(poll) requires nonzero(release) {
    push_frame(top,root,output);
    address frame=root;
    while(frame!=address()){
        let result=unsafe_position<EvaluationLink>(frame).output;
        if(poll(frame,result,context)!=0){release(take_frame(top));}
        frame=unsafe_position<address>(top);
    }
}

extern "C" void drain(address top,cfn<void,address> release) on cpu
    requires nonzero(release) {
    while(unsafe_position<address>(top)!=address()){
        release(take_frame(top));
    }
}
