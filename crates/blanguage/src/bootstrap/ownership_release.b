module bootstrap.ownership_release;

State ownership(address value) on cpu {
    u32 state=unsafe_position<u32>(value);
    if(state==1){return State::Owned;}
    if(state==3){return State::Conditional;}
    return State::Inactive;
}

extern "C" Entry entry(address owner,u32 pending,u32 stored_words) on cpu {
    if(pending!=0 && stored_words!=0 && ownership(owner)!=State::Inactive){return Entry::ErrorPosition;}
    return Entry::Present;
}

extern "C" TreeNext resume_tree(inout Tree tree,address value,u32 placed,PayloadOffsets offsets,FieldHost fields,address presence) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    Item item=returned_item(value);
    address ty=address();
    if(item.kind==4){ty=unsafe_address(address_bits(item.node)+offsets.value+offsets.value_ty);}
    if(tree.phase==TreePhase::Enter){
        if(item.kind!=3&&item.kind!=4){return TreeNext(TreeAction::Complete,0u64,address());}
        address owner=item.kind==3
            ? unsafe_address(address_bits(unsafe_position<address>(item.node))+offsets.data_ownership)
            : unsafe_address(address_bits(item.node)+offsets.ownership);
        State state=ownership(owner);
        if(state==State::Conditional){
            let condition=read_ownership(owner,presence).presence;
            unsafe_position<u32>(owner)=1;
            tree.phase=TreePhase::Done;
            return TreeNext(TreeAction::Conditional,0u64,condition);
        }
        if(state!=State::Owned){return TreeNext(TreeAction::Complete,0u64,address());}
        if(item.kind==3){
            tree.phase=TreePhase::Done;
            return TreeNext(TreeAction::Data,0u64,address());
        }
        tree.phase=TreePhase::Loaded;
        if(placed!=0){
            TypeNode shape=fields.types.inspect(ty);
            if(shape.task!=0||shape.cleanup!=0||shape.variants!=0u64){
                return TreeNext(TreeAction::Load,0u64,address());
            }
        }
    }
    if(tree.phase==TreePhase::Loaded){
        TypeNode shape=fields.types.inspect(ty);
        tree.phase=TreePhase::Done;
        if(shape.task!=0){
            return TreeNext(TreeAction::Task,0u64,address());
        }
        if(shape.cleanup!=0){
            return TreeNext(TreeAction::User,0u64,address());
        }
        if(shape.variants!=0u64){
            return TreeNext(TreeAction::Variant,0u64,address());
        }
        tree.index=shape.array!=0?u64(shape.count):shape.fields;
        tree.phase=TreePhase::Fields;
    }
    if(tree.phase==TreePhase::Fields){
        while(tree.index!=0u64){
            tree.index-=1u64;
            if(contains(fields.part(ty,tree.index).value,Property::Resources,fields.types)!=0){
                return TreeNext(TreeAction::Field,tree.index,address());
            }
        }
    }
    return TreeNext(TreeAction::Complete,0u64,address());
}

extern "C" VariantAction resume_variant(inout VariantPhase phase,usize index,usize count,address constant,BranchCode code) on cpu
    requires nonzero(code.swap) requires nonzero(code.emit) requires nonzero(code.blocks.take) {
    if(phase==VariantPhase::Enter){
        if(index+1u64==count){phase=VariantPhase::Done;return VariantAction::Drop;}
        phase=VariantPhase::Select;
        return VariantAction::Select;
    }
    if(phase==VariantPhase::Select){
        phase=VariantPhase::Done;
        if(address_bits(constant)!=0u64){
            return unsafe_position<u64>(constant)==0u64?VariantAction::Rest:VariantAction::Drop;
        }
        phase=VariantPhase::Yes;
        code.swap(code.builder,code.blocks.second);
        return VariantAction::Drop;
    }
    if(phase==VariantPhase::Yes){
        phase=VariantPhase::Emit;
        code.swap(code.builder,code.blocks.first);
        return VariantAction::Rest;
    }
    if(phase==VariantPhase::Emit){
        code.swap(code.builder,code.blocks.second);
        write_branch(code.output,code.condition,code.blocks);
        code.emit(code.builder,code.output,code.origin);
    }
    return VariantAction::Complete;
}
