module bootstrap.written_output;
extern "C" WrittenNeed written_advance(inout OutputCursor cursor,inout WrittenFacts facts,address context,cfn<u32,address,WrittenOp,u64,inout<WrittenFacts>> apply) on cpu
    requires nonzero(apply) {
    if(cursor.phase==1){
        cursor.phase=2;
        return WrittenNeed::ReturnedInitialized;
    }
    if(cursor.phase==2){return WrittenNeed::Complete;}

    apply(context,WrittenOp::Binding,0u64,facts);
    if(facts.kind==2){
        apply(context,WrittenOp::Resolve,0u64,facts);
        apply(context,WrittenOp::Prepare,0u64,facts);
        apply(context,WrittenOp::Available,0u64,facts);
        if(facts.available==0){return WrittenNeed::BadAvailable;}
    }
    apply(context,WrittenOp::Place,0u64,facts);
    if(facts.kind==1 || facts.variants==0){
        apply(context,WrittenOp::Initialized,0u64,facts);
        if(facts.initialized==0){
            if(apply(context,WrittenOp::Defer,0u64,facts)==0){return WrittenNeed::Complete;}
            if(facts.deferred==0){return WrittenNeed::BadInit;}
        }
    }
    if(facts.kind==1){
        u64 index=0u64;
        while(index<facts.fields){
            apply(context,WrittenOp::Register,index,facts);
            index+=1u64;
        }
        apply(context,WrittenOp::Plain,0u64,facts);
        return WrittenNeed::Complete;
    }
    cursor.phase=1;
    return WrittenNeed::Load;
}

extern "C" ConditionalNeed conditional_advance(inout OutputCursor cursor,inout ConditionalFacts facts,address context,cfn<u32,address,ConditionalOp,u64,inout<ConditionalFacts>> apply) on cpu
    requires nonzero(apply) {
    if(cursor.phase==0){
        apply(context,ConditionalOp::Binding,0u64,facts);
        apply(context,ConditionalOp::Place,0u64,facts);
        apply(context,ConditionalOp::Path,0u64,facts);
        u64 index=0u64;
        while(index<facts.guards){
            apply(context,ConditionalOp::Guard,index,facts);
            if(facts.possible!=0){
                if(facts.kind==2){
                    apply(context,ConditionalOp::Snapshot,index,facts);
                    apply(context,ConditionalOp::Prepare,index,facts);
                }
                apply(context,ConditionalOp::Selected,index,facts);
                apply(context,ConditionalOp::Initialized,index,facts);
                if(facts.initialized==0){
                    if(apply(context,ConditionalOp::Defer,index,facts)==0){return ConditionalNeed::Complete;}
                    if(facts.deferred==0){return ConditionalNeed::BadInit;}
                }
                if(facts.kind==2){apply(context,ConditionalOp::RestoreInitialization,index,facts);}
            }
            index+=1u64;
        }
        apply(context,ConditionalOp::RestorePath,0u64,facts);
        if(facts.kind==2){
            apply(context,ConditionalOp::Model,0u64,facts);
            cursor.phase=1;
            return ConditionalNeed::Resources;
        }
    }else{
        apply(context,ConditionalOp::RestorePath,0u64,facts);
    }

    u64 index=0u64;
    while(index<facts.fields){
        apply(context,ConditionalOp::Register,index,facts);
        index+=1u64;
    }
    apply(context,facts.kind==1?ConditionalOp::Plain:ConditionalOp::Rebind,0u64,facts);
    return ConditionalNeed::Complete;
}

extern "C" DataNeed data_advance(inout OutputCursor cursor,inout DataFacts facts,address context,cfn<u32,address,DataOp,u64,inout<DataFacts>> apply) on cpu
    requires nonzero(apply) {
    if(cursor.phase==0){
        apply(context,DataOp::Path,0u64,facts);
        u64 index=0u64;
        u64 count=min(facts.fields,facts.guards);
        while(index<count){
            apply(context,DataOp::FieldPath,index,facts);
            if(facts.possible!=0){
                apply(context,DataOp::Initialized,index,facts);
                if(facts.initialized==0){
                    if(apply(context,DataOp::Defer,index,facts)==0){return DataNeed::Complete;}
                    if(facts.deferred==0){return DataNeed::BadInit;}
                }
            }
            index+=1u64;
        }
        if(facts.resources!=0 && facts.nonzero!=0){
            cursor.phase=1;
            return DataNeed::Elements;
        }
    }
    if(cursor.phase==1){
        cursor.phase=2;
        return DataNeed::Resources;
    }
    apply(context,DataOp::Restore,0u64,facts);
    return DataNeed::Complete;
}

extern "C" ResourceNeed resource_advance(inout OutputCursor cursor,inout ResourceFacts facts,address context,cfn<u32,address,ResourceOp,u64,inout<ResourceFacts>> apply) on cpu
    requires nonzero(apply) {
    if(cursor.phase==0){
        apply(context,ResourceOp::Inspect,0u64,facts);
        if(facts.kind==2){
            apply(context,ResourceOp::Guard,0u64,facts);
            apply(context,ResourceOp::TruePath,0u64,facts);
            if(facts.possible!=0){
                apply(context,ResourceOp::ResolveData,0u64,facts);
                apply(context,ResourceOp::AvailableData,0u64,facts);
                if(facts.available==0){return ResourceNeed::BadData;}
                cursor.phase=1;
                return ResourceNeed::RequireData;
            }
        }else if(facts.kind==3 && facts.cleanup!=0){
            apply(context,ResourceOp::Guard,0u64,facts);
            apply(context,ResourceOp::TruePath,0u64,facts);
            if(facts.possible!=0){
                apply(context,ResourceOp::AvailableValue,0u64,facts);
                if(facts.available==0){return ResourceNeed::BadValue;}
            }
            apply(context,ResourceOp::FalsePath,0u64,facts);
            if(facts.possible!=0){
                apply(context,ResourceOp::MayOwnValue,0u64,facts);
                if(facts.may_own!=0){return ResourceNeed::BadValueAbsent;}
            }
        }
    }
    if(facts.kind==2){
        apply(context,ResourceOp::FalsePath,0u64,facts);
        if(facts.possible!=0){
            apply(context,ResourceOp::MayOwnData,0u64,facts);
            if(facts.may_own!=0){return ResourceNeed::BadDataAbsent;}
        }
        if(facts.moved!=0){apply(context,ResourceOp::MarkAbsent,0u64,facts);}
        return ResourceNeed::Complete;
    }
    if(facts.kind==3){
        u64 index=cursor.phase==2?cursor.index+1u64:0u64;
        while(index<facts.children){
            apply(context,ResourceOp::Child,index,facts);
            if(facts.present!=0){
                cursor.phase=2;
                cursor.index=index;
                return ResourceNeed::Recurse;
            }
            index+=1u64;
        }
    }
    return ResourceNeed::Complete;
}

extern "C" void restrict_ownership(address model,u32 offset,address context,
    cfn<OwnershipNode,address> inspect,cfn<void,address,address,u32> restrict_resource,
    cfn<OwnershipChild,address,u64,u32> child) on cpu
    requires nonzero(inspect) requires nonzero(restrict_resource) requires nonzero(child)
{
    OwnershipNode node=inspect(model);
    if(node.kind==2 || (node.kind==3 && node.resource!=0)) {
        restrict_resource(context,model,offset);
    }
    if(node.kind==3) {
        u64 i=0u64;
        while(i<node.children) {
            OwnershipChild item=child(model,i,node.variant);
            if(address_bits(item.model)!=0u64) {
                restrict_ownership(item.model,offset+item.offset,context,inspect,restrict_resource,child);
            }
            i+=1u64;
        }
    }
}

