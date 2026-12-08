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

extern "C" DropLoop begin_drop_loop(address context,u32 maximum,LoopHost host) on cpu
    requires nonzero(host.start) requires nonzero(host.load) requires nonzero(host.constant)
    requires nonzero(host.binary) requires nonzero(host.body)
{
    let slot = host.start(context);
    let cursor = host.load(context,slot);
    let zero = host.constant(context,0,LoopSite::Condition);
    let test = host.binary(context,LoopBinary::Positive,cursor,zero);
    host.body(context);
    let one = host.constant(context,1,LoopSite::Index);
    let index = host.binary(context,LoopBinary::Previous,cursor,one);
    return DropLoop(slot,index,test,maximum == 0 ? 0 : maximum - 1);
}

extern "C" void finish_drop_loop(address context,DropLoop loop,LoopHost host) on cpu
    requires nonzero(host.advance) requires nonzero(host.finish)
{
    host.advance(context,loop.slot,loop.index);
    host.finish(context,loop.test);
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
