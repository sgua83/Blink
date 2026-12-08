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

extern "C" DropLoop begin_drop_loop(address context,u32 maximum,usize length,LoopCode code) on cpu
    requires nonzero(code.slot) requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(code.swap)
{
    let slot=code.slot(context);
    write_local(code.output,OP_STORE_LOCAL,slot,length);
    code.emit(context,code.output,LoopSite::Cursor);
    code.swap(context,code.blocks.second);

    let cursor=code.reg(context,NATIVE_U32);
    write_local(code.output,OP_LOAD_LOCAL,cursor,slot);
    code.emit(context,code.output,LoopSite::Condition);
    let zero=code.reg(context,NATIVE_U32);
    write_constant(code.output,zero,NATIVE_U32,0u64);
    code.emit(context,code.output,LoopSite::Condition);
    let test=code.reg(context,NATIVE_BOOL);
    write_binary(code.output,test,NATIVE_COMPARE,u8(COMPARE_GREATER),cursor,zero);
    code.emit(context,code.output,LoopSite::Condition);
    code.swap(context,code.blocks.first);

    let one=code.reg(context,NATIVE_U32);
    write_constant(code.output,one,NATIVE_U32,1u64);
    code.emit(context,code.output,LoopSite::Index);
    let index=code.reg(context,NATIVE_U32);
    write_binary(code.output,index,NATIVE_SUBTRACT,u8(0),cursor,one);
    code.emit(context,code.output,LoopSite::Index);
    return DropLoop(slot,index,test,maximum == 0 ? 0 : maximum - 1);
}

extern "C" void finish_drop_loop(address context,DropLoop loop,LoopCode code) on cpu
    requires nonzero(code.emit) requires nonzero(code.swap) requires nonzero(code.blocks.take)
{
    write_local(code.output,OP_STORE_LOCAL,loop.slot,loop.index);
    code.emit(context,code.output,LoopSite::Advance);
    code.swap(context,code.blocks.second);
    write_loop(code.output,loop.test,code.blocks);
    code.emit(context,code.output,LoopSite::Loop);
}

extern "C" CleanupInput prepare_cleanup_input(address context,u32 dataset,u32 owns,usize count,
    cfn<void,address,usize> emit_register) on cpu requires nonzero(emit_register)
{
    if (dataset != 0) { return CleanupInput::Dataset; }
    usize component = 0u64;
    while (component < count) {
        emit_register(context,component);
        component += 1u64;
    }
    return owns != 0 ? CleanupInput::Owned : CleanupInput::Value;
}
