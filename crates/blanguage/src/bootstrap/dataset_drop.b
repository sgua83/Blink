module bootstrap.dataset_drop;

extern "C" ParentRelease parent_release(u32 children,u32 nonempty,u32 stored) on cpu {
    if (children != 0 && nonempty != 0) {
        return stored != 0 ? ParentRelease::RefreshElements : ParentRelease::Elements;
    }
    return stored != 0 ? ParentRelease::StoredHandle : ParentRelease::Handle;
}

extern "C" ElementRelease element_release(address model) on cpu {
    u32 kind=unsafe_position<u32>(model);
    return kind==u32(ContractElementFactsKind::Unknown) || kind==u32(ContractElementFactsKind::Input) ||
        kind==u32(ContractElementFactsKind::Cleanup) ? ElementRelease::Native : ElementRelease::Owned;
}

extern "C" void resume_drop_loop(inout DropLoop loop,address builder,u32 maximum,usize length,LoopCode code) on cpu
    requires nonzero(code.slot) requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(code.swap)
    requires nonzero(code.blocks.take)
{
    if(loop.waiting!=0){
        write_local(code.output,OP_STORE_LOCAL,loop.slot,loop.index);
        code.emit(builder,code.output,code.origins[u32(LoopSite::Advance)]);
        code.swap(builder,code.blocks.second);
        write_loop(code.output,loop.test,code.blocks);
        code.emit(builder,code.output,code.origins[u32(LoopSite::Loop)]);
        return;
    }

    let slot=code.slot(builder);
    write_local(code.output,OP_STORE_LOCAL,slot,length);
    code.emit(builder,code.output,code.origins[u32(LoopSite::Cursor)]);
    code.swap(builder,code.blocks.second);

    let cursor=code.reg(builder,NATIVE_U32);
    write_local(code.output,OP_LOAD_LOCAL,cursor,slot);
    code.emit(builder,code.output,code.origins[u32(LoopSite::Condition)]);
    let zero=code.reg(builder,NATIVE_U32);
    write_constant(code.output,zero,NATIVE_U32,0u64);
    code.emit(builder,code.output,code.origins[u32(LoopSite::Condition)]);
    let test=code.reg(builder,NATIVE_BOOL);
    write_binary(code.output,test,NATIVE_COMPARE,u8(COMPARE_GREATER),cursor,zero);
    code.emit(builder,code.output,code.origins[u32(LoopSite::Condition)]);
    code.swap(builder,code.blocks.first);

    let one=code.reg(builder,NATIVE_U32);
    write_constant(code.output,one,NATIVE_U32,1u64);
    code.emit(builder,code.output,code.origins[u32(LoopSite::Index)]);
    let index=code.reg(builder,NATIVE_U32);
    write_binary(code.output,index,NATIVE_SUBTRACT,u8(0),cursor,one);
    code.emit(builder,code.output,code.origins[u32(LoopSite::Index)]);
    loop=DropLoop(slot,index,test,1,maximum-1);
}
