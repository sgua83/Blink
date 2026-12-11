module bootstrap.call_execution;
import bootstrap.ordered_tree;
extern "C" InvokeNeed advance_invoke(inout Phase cursor,InvokeFacts facts) on cpu {
 if(cursor.phase==1){return facts.kernel==0 ? InvokeNeed::Native : InvokeNeed::Domain;}
 if(facts.external!=0){return InvokeNeed::External;}
 if(facts.compiled!=0&&facts.domain==0){
  if(facts.application==0&&facts.target!=CallTarget::Cpu){return InvokeNeed::InvalidCompiledTarget;}
  return InvokeNeed::Native;
 }
 if(facts.domain!=0){
  if(facts.entry==0){return InvokeNeed::InvalidDomain;}
  if(facts.callee_target==CallTarget::Cpu){cursor.phase=1;return InvokeNeed::Kernel;}
  return InvokeNeed::Domain;
 }
 if(facts.kind==CallKind::Cooperative){return InvokeNeed::InvalidCooperative;}
 if(facts.kind==CallKind::Constant){return InvokeNeed::InvalidConstant;}
 if((facts.callee_target==CallTarget::Cpu&&facts.target==CallTarget::Cpu)||(facts.entry!=0&&facts.callee_target!=CallTarget::Gpu)){return InvokeNeed::Native;}
 return InvokeNeed::Inline;
}
extern "C" CooperateNeed cooperate_declaration(u32 root,u64 arguments,CooperateDeclaration callee) on cpu {
    if(root==0){return CooperateNeed::InvalidRoot;}
    if(callee.present==0){return CooperateNeed::Unknown;}
    if(callee.kind!=CallKind::Cooperative){return CooperateNeed::InvalidKind;}
    return arguments==callee.parameters ? CooperateNeed::Call : CooperateNeed::CountMismatch;
}

extern "C" CallBinding bind_invocation(u32 present,u32 explicit_source) on cpu {
    if(present==0){return CallBinding::Empty;}
    return explicit_source==0 ? CallBinding::Bound : CallBinding::Explicit;
}

extern "C" ParameterError parameter_error(ParameterFacts facts) on cpu {
 if(facts.owns!=0&&(facts.tile!=0||(facts.access!=CallAccess::Value&&facts.access!=CallAccess::Read&&facts.access!=CallAccess::Write&&facts.access!=CallAccess::InOut)||facts.kind!=CallKind::Value||facts.target!=CallTarget::Cpu)){return ParameterError::Owned;}
 if(facts.tile!=0&&facts.views!=0){return ParameterError::Tile;}
 if(facts.access==CallAccess::Atomic&&facts.tile==0&&facts.views!=0){return ParameterError::Atomic;}
 return ParameterError::None;
}
extern "C" u32 environment_plain(address iterator,u32 facts,cfn<BindingState,address> next) on cpu requires nonzero(next) {
 while(true){
  BindingState state=next(iterator);
  if(state==BindingState::End){return 1;}
  if(state==BindingState::Other||state==BindingState::Resource){return 0;}
  if(facts!=0&&state==BindingState::Facts){return 0;}
 }
}
extern "C" u32 keep_position(address iterator,address position,cfn<u32,address,address> next) on cpu requires nonzero(next) {
 while(true){u32 item=next(iterator,position);if(item==0){return 1;}if(item==2){return 0;}}
}
bool plain_result(InlineFacts facts) on cpu {return facts.result_borrows==0&&facts.result_owns==0;}
bool dataset_access(CallAccess wanted,CallAccess actual) on cpu {
 return (wanted==CallAccess::Read&&(actual==CallAccess::Read||actual==CallAccess::InOut))
  ||(wanted==CallAccess::Write&&(actual==CallAccess::Write||actual==CallAccess::InOut))
  ||(wanted==CallAccess::Atomic&&actual==CallAccess::Atomic)
  ||(wanted==CallAccess::InOut&&actual==CallAccess::InOut);
}
InlineNeed inline_operation(inout InlineCursor cursor, InlineFacts facts) on cpu {
  if(cursor.phase==0){
   if(facts.callee_target!=CallTarget::Compute&&facts.callee_target!=facts.target){return InlineNeed::InvalidTarget;}
   cursor.phase=1;return InlineNeed::Recursion;
  }
  if(cursor.phase==1){
   if(facts.recursive!=0){return facts.target!=CallTarget::Gpu&&facts.kind==CallKind::Value ? InlineNeed::Native : InlineNeed::InvalidRecursion;}
   cursor.phase=2;return InlineNeed::ResultName;
  }
  if(cursor.phase==2){
   if(cursor.index>=facts.parameters||cursor.index>=facts.arguments){cursor.phase=20;return InlineNeed::Resolve;}
   cursor.phase=4;return InlineNeed::Parameter;
  }
  if(cursor.phase==4){
   cursor.phase=5;if(facts.argument==ArgumentKind::Scoped){return InlineNeed::UnwrapScoped;}
  }
  if(cursor.phase==5){
   cursor.phase=6;if(facts.argument==ArgumentKind::Value&&facts.access==CallAccess::Read){return InlineNeed::MaterializeRead;}
  }
  if(cursor.phase==6){
   if(facts.acceleration!=0){
    if(facts.argument!=ArgumentKind::Acceleration){return InlineNeed::InvalidAcceleration;}
    cursor.phase=98;return InlineNeed::Acceleration;
   }
   if(facts.texture!=0){
    if(facts.argument!=ArgumentKind::Texture){return InlineNeed::InvalidTexture;}
    cursor.phase=98;return InlineNeed::Texture;
   }
   cursor.phase=7;return InlineNeed::ParameterType;
  }
  if(cursor.phase==7){
   if(facts.dataset!=0&&facts.tile==0&&facts.argument==ArgumentKind::Dataset){cursor.phase=8;return InlineNeed::DatasetType;}
   if(facts.dataset==0&&facts.tile==0){
    if(facts.argument==ArgumentKind::Atomic&&facts.access==CallAccess::Atomic){cursor.phase=98;return InlineNeed::Atomic;}
    if(facts.argument==ArgumentKind::Reference&&(facts.access==CallAccess::Read||facts.access==CallAccess::Write||facts.access==CallAccess::InOut)){cursor.phase=11;return InlineNeed::ReferenceType;}
    if(facts.argument==ArgumentKind::Value&&facts.access==CallAccess::Value){cursor.phase=98;return InlineNeed::Value;}
   }
   if(facts.dataset==0&&facts.tile!=0&&facts.argument==ArgumentKind::Tile){cursor.phase=12;return InlineNeed::TileType;}
   return InlineNeed::InvalidArgument;
  }
  if(cursor.phase==8){
   if(!dataset_access(facts.access,facts.actual_access)){return InlineNeed::InvalidDatasetAccess;}
   cursor.phase=9;if(facts.access==CallAccess::Write){return InlineNeed::DatasetWrite;}
  }
  if(cursor.phase==9){cursor.phase=10;return InlineNeed::DatasetAccess;}
  if(cursor.phase==10){
   if(facts.counted!=0){cursor.phase=13;return InlineNeed::DatasetShape;}
   cursor.phase=98;return InlineNeed::Dataset;
  }
  if(cursor.phase==13){
   if(facts.expected_count.present!=facts.actual_count.present||(facts.expected_count.present!=0&&facts.expected_count.value!=facts.actual_count.value)){return InlineNeed::InvalidShape;}
   cursor.phase=98;return InlineNeed::Dataset;
  }
  if(cursor.phase==11){
   cursor.phase=98;
   if(facts.access==CallAccess::Read){return InlineNeed::ReferenceRead;}
   if(facts.access==CallAccess::Write){return InlineNeed::ReferenceWrite;}
   return InlineNeed::ReferenceInOut;
  }
  if(cursor.phase==12){
   if(facts.access!=facts.actual_access){return InlineNeed::InvalidTileAccess;}
   cursor.phase=98;return InlineNeed::Tile;
  }
  if(cursor.phase==98){cursor.index+=1u64;cursor.phase=2;}
  if(cursor.phase==20){cursor.phase=21;return InlineNeed::Prove;}
  if(cursor.phase==21){cursor.phase=22;return InlineNeed::Assume;}
  if(cursor.phase==22){cursor.phase=23;return InlineNeed::EnterEnvironment;}
  if(cursor.phase==23){cursor.phase=24;return InlineNeed::AssignedNames;}
  if(cursor.phase==24){cursor.phase=25;return facts.kind==CallKind::Cooperative ? InlineNeed::EnterCooperativeContext : InlineNeed::EnterContext;}
  if(cursor.phase==25){cursor.phase=26;return InlineNeed::InitializationInputs;}
  if(cursor.phase==26){
   cursor.initialization=facts.input_plain;
   if(cursor.initialization!=0&&facts.unit==0&&facts.never==0){
    if(facts.result_ready==0){cursor.phase=27;return InlineNeed::ResultProperties;}
    cursor.initialization=plain_result(facts) ? 1 : 0;
   }
   cursor.phase=28;
  }
  if(cursor.phase==27){cursor.initialization=plain_result(facts) ? 1 : 0;cursor.phase=28;}
  if(cursor.phase==28){cursor.phase=29;if(cursor.initialization!=0){return InlineNeed::IsolateInitialization;}}
  if(cursor.phase==29){cursor.phase=30;return InlineNeed::Materialize;}
  if(cursor.phase==30){cursor.phase=31;return InlineNeed::OutputInputs;}
  if(cursor.phase==31){cursor.phase=32;return InlineNeed::BoundsInputs;}
  if(cursor.phase==32){
   cursor.bounds=facts.input_plain;
   if(cursor.bounds!=0&&facts.unit==0&&facts.never==0){
    if(facts.result_ready==0){cursor.phase=33;return InlineNeed::ResultProperties;}
    cursor.bounds=plain_result(facts) ? 1 : 0;
    if(cursor.bounds!=0){cursor.phase=70;return InlineNeed::ResultFacts;}
   }
   cursor.phase=34;
  }
  if(cursor.phase==33){cursor.bounds=plain_result(facts) ? 1 : 0;if(cursor.bounds!=0){cursor.phase=70;return InlineNeed::ResultFacts;}cursor.phase=34;}
  if(cursor.phase==70){cursor.bounds=facts.result_facts==0 ? 1 : 0;cursor.phase=34;}
  if(cursor.phase==34){cursor.phase=35;return InlineNeed::EnterPath;}
  if(cursor.phase==35){cursor.phase=36;return InlineNeed::Body;}
  if(cursor.phase==36){cursor.phase=37;if(cursor.initialization!=0){return InlineNeed::RestoreInitialization;}}
  if(cursor.phase==37){cursor.phase=38;return InlineNeed::MarkResult;}
  if(cursor.phase==38){cursor.phase=39;return InlineNeed::PopCall;}
  if(cursor.phase==39){
   if(facts.continuing==0){cursor.phase=50;return InlineNeed::RestoreEnvironment;}
   cursor.phase=40;return cursor.bounds!=0 ? InlineNeed::RestorePath : InlineNeed::JoinPath;
  }
  if(cursor.phase==40){cursor.phase=41;cursor.index=0u64;return InlineNeed::ReturnedStorage;}
  if(cursor.phase==41){
   if(cursor.index<facts.items){cursor.phase=42;return InlineNeed::Update;}
   cursor.phase=43;return InlineNeed::RestoreEnvironment;
  }
  if(cursor.phase==42){cursor.index+=1u64;cursor.phase=41;}
  if(cursor.phase==43){cursor.index=0u64;cursor.phase=44;}
  if(cursor.phase==44){
   if(cursor.index>=facts.items){cursor.phase=51;return InlineNeed::FilterInitialization;}
   cursor.part=0u64;cursor.phase=45;return InlineNeed::InspectUpdate;
  }
  if(cursor.phase==45){
   if(facts.access==CallAccess::Write&&cursor.part<facts.positions){cursor.phase=46;return InlineNeed::InspectPosition;}
   cursor.index+=1u64;cursor.phase=44;
  }
  if(cursor.phase==46){
   if(facts.parameter_position!=0){cursor.phase=47;return InlineNeed::InsertScope;}
   cursor.part+=1u64;cursor.phase=45;
  }
  if(cursor.phase==47){cursor.part+=1u64;cursor.phase=45;}
  if(cursor.phase==51){cursor.index=0u64;cursor.phase=52;}
  if(cursor.phase==52){
   if(cursor.index>=facts.items){cursor.phase=56;cursor.index=0u64;return InlineNeed::BeginProofs;}
   cursor.phase=53;return InlineNeed::OutputDeclared;
  }
  if(cursor.phase==53){cursor.phase=54;if(facts.declared!=0){return InlineNeed::ForgetOutput;}}
  if(cursor.phase==54){cursor.phase=55;return InlineNeed::InitializeOutput;}
  if(cursor.phase==55){cursor.index+=1u64;cursor.phase=52;}
  if(cursor.phase==56){
   if(cursor.index<facts.items){cursor.phase=57;return InlineNeed::AssignProof;}
   cursor.phase=50;
  }
  if(cursor.phase==57){cursor.index+=1u64;cursor.phase=56;}
  if(cursor.phase==50){cursor.phase=60;cursor.index=0u64;return InlineNeed::RestoreContext;}
  if(cursor.phase==60){
   if(cursor.index<facts.held){cursor.phase=61;return InlineNeed::FinishScoped;}
   return InlineNeed::Complete;
  }
  if(cursor.phase==61){cursor.index+=1u64;cursor.phase=60;}
 return InlineNeed::Next;
}

extern "C" InlineNeed advance_inline(inout InlineCursor cursor, inout InlineFacts facts,
    address context, cfn<u32,address,InlineNeed,u64,u64,inout<InlineFacts>> apply) on cpu requires nonzero(apply) {
    while (true) {
        InlineNeed operation=inline_operation(cursor,facts);
        if (u32(operation)<u32(InlineNeed::InvalidTarget)) {
            if (apply(context,operation,cursor.index,cursor.part,facts)==0) { return InlineNeed::Failed; }
        } else if (operation!=InlineNeed::Next) { return operation; }
    }
}

bool domain_reads(CallAccess access) on cpu {return access==CallAccess::Read||access==CallAccess::InOut||access==CallAccess::Atomic;}
bool write_access(CallAccess access) on cpu {return access==CallAccess::Write||access==CallAccess::InOut||access==CallAccess::Atomic;}
extern "C" DomainParameterNeed bind_domain_parameters(inout DomainParameterCursor cursor, u64 count,
    DomainParameterFacts facts) on cpu {
    if (cursor.phase == DomainParameterPhase::BoundDataset) {
        if (facts.present != 0 && (write_access(facts.previous) || write_access(facts.access)) &&
            !(facts.previous == CallAccess::Atomic && facts.access == CallAccess::Atomic)) {
            cursor.alias_conflict = 1;
        }
        cursor.index += 1u64;
    } else if (cursor.phase == DomainParameterPhase::BoundRoot) {
        cursor.index += 1u64;
    } else if (cursor.phase != DomainParameterPhase::Start) {
        if (cursor.phase == DomainParameterPhase::Inspect) {
            if (facts.argument == ArgumentKind::Texture) {
                if (facts.access != CallAccess::Read) { return DomainParameterNeed::InvalidTexture; }
                cursor.phase = DomainParameterPhase::Texture;
                return DomainParameterNeed::Texture;
            }
            if (facts.argument == ArgumentKind::Dataset) {
                cursor.phase = DomainParameterPhase::Dataset;
                return DomainParameterNeed::DatasetType;
            }
            if (facts.argument != ArgumentKind::Acceleration) {
                cursor.phase = DomainParameterPhase::Value;
                return DomainParameterNeed::ValueType;
            }
            if (facts.acceleration == 0 || facts.dataset != 0 || facts.access != CallAccess::Read) {
                return DomainParameterNeed::InvalidAcceleration;
            }
        }
        if (cursor.phase == DomainParameterPhase::Texture && facts.present == 0) { return DomainParameterNeed::InvalidTexture; }
        if (cursor.phase == DomainParameterPhase::Value && (facts.dataset != 0 || facts.same == 0)) {
            return DomainParameterNeed::InvalidValue;
        }
        if (cursor.phase == DomainParameterPhase::Dataset) {
            if (facts.dataset == 0 || facts.same == 0) { return DomainParameterNeed::InvalidDataset; }
            if (facts.counted != 0) {
                cursor.phase = DomainParameterPhase::Shape;
                return DomainParameterNeed::Shape;
            }
        }
        if (cursor.phase == DomainParameterPhase::Shape &&
            (facts.expected_count.present != facts.actual_count.present ||
             (facts.expected_count.present != 0 && facts.expected_count.value != facts.actual_count.value))) {
            return DomainParameterNeed::InvalidShape;
        }
        if (cursor.phase == DomainParameterPhase::Dataset || cursor.phase == DomainParameterPhase::Shape) {
            if ((domain_reads(facts.access) && !domain_reads(facts.actual_access)) ||
                (write_access(facts.access) && !write_access(facts.actual_access))) {
                return DomainParameterNeed::InvalidAccess;
            }
            cursor.phase = DomainParameterPhase::BoundDataset;
            return DomainParameterNeed::BindDataset;
        }
        cursor.phase = DomainParameterPhase::BoundRoot;
        return DomainParameterNeed::BindRoot;
    }
    if (cursor.index < count) {
        cursor.phase = DomainParameterPhase::Inspect;
        return DomainParameterNeed::Parameter;
    }
    return cursor.alias_conflict != 0 ? DomainParameterNeed::InvalidAlias : DomainParameterNeed::Complete;
}

extern "C" DomainCallNeed prepare_domain_call(inout DomainCallCursor cursor, DomainCallFacts facts) on cpu {
    if (cursor.phase == DomainCallPhase::Start) {
        if (facts.domain == 0) { return DomainCallNeed::InvalidDomain; }
        if (facts.arguments != facts.parameters) { return DomainCallNeed::InvalidCount; }
        if (facts.target != facts.callee_target && facts.callee_target != CallTarget::Compute) { return DomainCallNeed::InvalidTarget; }
    }
    if (cursor.phase == DomainCallPhase::Root) { cursor.index += 1u64; }
    if (cursor.phase == DomainCallPhase::Start || cursor.phase == DomainCallPhase::Root) {
        if (cursor.index < facts.arguments) {
            cursor.phase = DomainCallPhase::Root;
            return DomainCallNeed::Argument;
        }
        cursor.phase = DomainCallPhase::Specialize;
        if (facts.explicit != 0) { return DomainCallNeed::Explicit; }
    }
    if (cursor.phase == DomainCallPhase::Specialize) {
        cursor.phase = DomainCallPhase::Bind;
        return DomainCallNeed::Specialize;
    }
    return DomainCallNeed::Bind;
}


DomainExecutionNeed execute_compiled_domain(inout DomainExecutionFacts facts, address context,
    cfn<u32,address,DomainAction,u64,inout<DomainExecutionFacts>> apply) on cpu requires nonzero(apply) {
    if (apply(context, DomainAction::Compiled, 0u64, facts) == 0) { return DomainExecutionNeed::Failed; }
    u64 index = 0u64;
    while (index < facts.items) {
        apply(context, DomainAction::Argument, index, facts);
        index += 1u64;
    }
    apply(context, DomainAction::Segment, 0u64, facts);
    if (facts.segment_start != facts.stage) { apply(context, DomainAction::SegmentFacts, 0u64, facts); }

    apply(context, DomainAction::Writes, 0u64, facts);
    index = 0u64;
    while (index < facts.items) {
        apply(context, DomainAction::BeginWrite, index, facts);
        u64 region = 0u64;
        while (region < facts.regions) {
            apply(context, DomainAction::WriteRegion, region, facts);
            region += 1u64;
        }
        index += 1u64;
    }
    apply(context, DomainAction::Outputs, 0u64, facts);
    index = 0u64;
    while (index < facts.items) {
        apply(context, DomainAction::Output, index, facts);
        index += 1u64;
    }
    apply(context, DomainAction::Publish, 0u64, facts);

    apply(context, DomainAction::Guarantees, 0u64, facts);
    index = 0u64;
    while (index < facts.items) {
        apply(context, DomainAction::Guarantee, index, facts);
        if (facts.domain == facts.count) { return DomainExecutionNeed::InvalidPrefix; }
        index += 1u64;
    }
    return DomainExecutionNeed::Complete;
}

extern "C" DomainExecutionNeed advance_domain_execution(inout DomainExecutionPhase phase, u32 compiled,
    inout DomainExecutionFacts facts, address context, cfn<u32,address,DomainAction,u64,inout<DomainExecutionFacts>> apply)
    on cpu requires nonzero(apply) {
    if (phase == DomainExecutionPhase::Start) {
        apply(context, DomainAction::Contracts, 0u64, facts);
        if (apply(context, DomainAction::Lengths, 0u64, facts) == 0) { return DomainExecutionNeed::Failed; }
        u64 index = 0u64;
        while (index < facts.items) {
            if (apply(context, DomainAction::LengthPair, index, facts) == 0) { return DomainExecutionNeed::InvalidLength; }
            index += 1u64;
        }
        if (apply(context, DomainAction::Requirements, 0u64, facts) == 0) { return DomainExecutionNeed::Failed; }
        phase = DomainExecutionPhase::Elements;
        return DomainExecutionNeed::Elements;
    }
    if (phase == DomainExecutionPhase::Elements) {
        if (apply(context, DomainAction::ProveElements, 0u64, facts) == 0) { return DomainExecutionNeed::Failed; }
        u64 index = 0u64;
        while (index < facts.items) {
            if (apply(context, DomainAction::Prefix, index, facts) == 0) { return DomainExecutionNeed::Failed; }
            index += 1u64;
        }
        apply(context, DomainAction::Source, 0u64, facts);
        if (compiled == 0) {
            apply(context, DomainAction::Enter, 0u64, facts);
            phase = DomainExecutionPhase::Expanded;
            return DomainExecutionNeed::Expand;
        }
        DomainExecutionNeed completion = execute_compiled_domain(facts, context, apply);
        if (completion != DomainExecutionNeed::Complete) { return completion; }
    } else {
        if (apply(context, DomainAction::Proved, 0u64, facts) == 0) { return DomainExecutionNeed::Failed; }
        apply(context, DomainAction::Leave, 0u64, facts);
    }
    apply(context, DomainAction::Grants, 0u64, facts);
    u64 index = 0u64;
    while (index < facts.items) {
        apply(context, DomainAction::Grant, index, facts);
        index += 1u64;
    }
    return DomainExecutionNeed::Complete;
}

extern "C" u32 native_dataset_access(CallAccess wanted, CallAccess actual) on cpu {
    return dataset_access(wanted, actual) ? 1 : 0;
}

bool reference_sources(address borrow,
    cfn<ContractReferenceBorrow,address> get_borrow,
    cfn<ContractReferenceSource,address> get_source,
    cfn<ContractReferenceWord,address,usize> get_word) on cpu
    requires nonzero(get_borrow) requires nonzero(get_source) requires nonzero(get_word) {
    let input = get_borrow(borrow);
    if (input.has_input != 0 || input.has_call != 0) { return false; }
    FactCursor cursor = ordered_tree_cursor(input.tree, input.stride);
    while (true) {
        let edge = ordered_tree_step(input.tree, input.stride, address_of(cursor), 0);
        if (edge == address()) { return true; }
        let source = get_source(edge);
        if (source.kind == ContractReferenceKind::ParameterStorage) { continue; }
        if (source.kind == ContractReferenceKind::Other || source.words != source.parts) { return false; }
        usize index = 0u64;
        while (index < source.words) {
            let word = get_word(source.position, index);
            if (u64(word.offset) + u64(word.width) > u64(source.base_size)) { return false; }
            index += 1u64;
        }
        if (source.kind == ContractReferenceKind::DerivedPosition
            && !reference_sources(source.parent, get_borrow, get_source, get_word)) {
            return false;
        }
    }
}

bool contract_memory_write(ContractEffect effect) on cpu {
    return effect.kind == ContractEffectKind::WrittenPosition
        || ((effect.kind == ContractEffectKind::Memory || effect.kind == ContractEffectKind::Dataset) && write_access(effect.access));
}

ContractEffect contract_effect_at(address effects, usize index) on cpu {
    return unsafe_position<ContractEffect>(unsafe_address(address_bits(effects) + index * size_of<ContractEffect>()));
}

extern "C" bool classify_contract_access(address effects, usize count, ContractQuery query,
    cfn<ContractReferenceBorrow,address> borrow,
    cfn<ContractReferenceSource,address> source,
    cfn<ContractReferenceWord,address,usize> word) on cpu
    requires nonzero(borrow) requires nonzero(source) requires nonzero(word) {
    let only_references = query == ContractQuery::ReferenceWrites;
    usize index = 0u64;
    while (index < count) {
        let effect = contract_effect_at(effects, index);
        if (effect.kind == ContractEffectKind::Ownership) { return false; }
        if (effect.kind == ContractEffectKind::Resource && only_references) { return false; }
        if (contract_memory_write(effect)
            && (!only_references || effect.kind == ContractEffectKind::Dataset
                || !reference_sources(effect.borrow, borrow, source, word))) {
            return false;
        }
        index += 1u64;
    }
    return true;
}

extern "C" bool project_contract_memory(address effects, usize count,
    bool written_values, address output, cfn<bool, address, ContractEffect> project) on cpu
    requires nonzero(project) {
    usize index = 0u64;
    while (index < count) {
        ContractEffect effect = contract_effect_at(effects, index);
        if (contract_memory_write(effect)) {
            if (!written_values) { effect.written = address(); }
            if (!project(output, effect)) { return false; }
        }
        index += 1u64;
    }
    return true;
}

