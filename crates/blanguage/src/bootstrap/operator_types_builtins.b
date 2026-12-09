module bootstrap.operator_types_builtins;

bool source_spelling<const N:u32>(address bytes, usize length, read array<u8,N> expected) on cpu {
    if (length != usize(N)) { return false; }
    for (index in 0..N) {
        if (unsafe_position<u8>(unsafe_address(address_bits(bytes) + u64(index))) != expected[index]) {
            return false;
        }
    }
    return true;
}
AtomicBuiltin impl_source_atomic(address bytes, usize length, bool statement) on cpu {
    if (source_spelling(bytes, length, "store")) {
        return AtomicBuiltin(AtomicSourceKind::Store, Access::Write, 3, 2);
    }
    if (statement) { return AtomicBuiltin(AtomicSourceKind::Unknown, Access::Value, 0, 0); }
    if (source_spelling(bytes, length, "load")) {
        return AtomicBuiltin(AtomicSourceKind::Load, Access::Read, 2, 1);
    }
    if (source_spelling(bytes, length, "compare_exchange")) {
        return AtomicBuiltin(AtomicSourceKind::CompareExchange, Access::InOut, 5, 3);
    }
    AtomicSourceKind kind;
    if (source_spelling(bytes, length, "add")) { kind = AtomicSourceKind::Add; }
    else if (source_spelling(bytes, length, "sub")) { kind = AtomicSourceKind::Sub; }
    else if (source_spelling(bytes, length, "exchange")) { kind = AtomicSourceKind::Exchange; }
    else if (source_spelling(bytes, length, "min")) { kind = AtomicSourceKind::Min; }
    else if (source_spelling(bytes, length, "max")) { kind = AtomicSourceKind::Max; }
    else if (source_spelling(bytes, length, "and")) { kind = AtomicSourceKind::And; }
    else if (source_spelling(bytes, length, "or")) { kind = AtomicSourceKind::Or; }
    else if (source_spelling(bytes, length, "xor")) { kind = AtomicSourceKind::Xor; }
    else { return AtomicBuiltin(AtomicSourceKind::Unknown, Access::Value, 0, 0); }
    return AtomicBuiltin(kind, Access::InOut, 3, 2);
}
AtomicBuiltin impl_source_atomic_name(address bytes,usize length,bool statement) on cpu {
    if(length>=7u64&&source_spelling(bytes,7u64,"atomic_")){
        return impl_source_atomic(unsafe_address(address_bits(bytes)+7u64),length-7u64,statement);
    }
    return AtomicBuiltin(AtomicSourceKind::Unknown,Access::Value,0,0);
}
u32 impl_source_custom_reduce(address bytes,usize length) on cpu {
    usize size=length;
    if(size>=4u64&&source_spelling(unsafe_address(address_bits(bytes)+u64(size)-4u64),4u64,"_map")){size-=4u64;}
    if(source_spelling(bytes,size,"reduce")){return 1;}
    if(source_spelling(bytes,size,"scan_exclusive")){return 2;}
    if(source_spelling(bytes,size,"scan_segmented_exclusive")){return 3;}
    if(source_spelling(bytes,size,"reduce_segmented")){return 4;}
    return 0;
}
BuiltinCallStep builtin_call_need(BuiltinCallCursor cursor,BuiltinCallNeed need) on cpu {
    return BuiltinCallStep(cursor,need,AtomicBuiltin(AtomicSourceKind::Unknown,Access::Value,0,0));
}
BuiltinCallStep builtin_call_values(BuiltinCallCursor cursor,address bytes,usize length) on cpu {
    if(source_spelling(bytes,length,"address_of")){return builtin_call_need(cursor,BuiltinCallNeed::AddressOf);}
    BuiltinCallCursor c=cursor;c.phase=3;c.index=0u64;
    return builtin_call_need(c,BuiltinCallNeed::Values);
}
BuiltinCallStep impl_builtin_call_step(BuiltinCallCursor cursor,BuiltinCallFacts facts,address bytes,usize length) on cpu {
    BuiltinCallCursor c=cursor;
    if(c.phase==0){
        if(source_spelling(bytes,length,"c_function")){return builtin_call_need(c,BuiltinCallNeed::CFunction);}
        if(source_spelling(bytes,length,"Ok")||source_spelling(bytes,length,"Err")){return builtin_call_need(c,BuiltinCallNeed::ResultContext);}
        if(source_spelling(bytes,length,"upload")||source_spelling(bytes,length,"download")){return builtin_call_need(c,BuiltinCallNeed::Transfer);}
        if(source_spelling(bytes,length,"println")){return builtin_call_need(c,BuiltinCallNeed::Println);}
        if(source_spelling(bytes,length,"texture_sample")){return builtin_call_need(c,BuiltinCallNeed::TextureSample);}
        if(source_spelling(bytes,length,"append")){return builtin_call_need(c,BuiltinCallNeed::Append);}
        c.collective=impl_source_collective(bytes,length).form;
        if(c.collective==CollectiveForm::TileReduce||c.collective==CollectiveForm::TileScan){return builtin_call_need(c,BuiltinCallNeed::TileCollective);}
        if(source_spelling(bytes,length,"tile_publish")){return builtin_call_need(c,BuiltinCallNeed::TilePublish);}
        if(source_spelling(bytes,length,"tile_input")){return builtin_call_need(c,BuiltinCallNeed::TileInput);}
        c.phase=1;return builtin_call_need(c,BuiltinCallNeed::Subgroup);
    }
    if(c.phase==1){
        if(facts.present!=0){return builtin_call_need(c,BuiltinCallNeed::SubgroupResult);}
        if(source_spelling(bytes,length,"trace_any")){return builtin_call_need(c,BuiltinCallNeed::RayQueryAny);}
        if(source_spelling(bytes,length,"trace_closest")){return builtin_call_need(c,BuiltinCallNeed::RayQueryClosest);}
        if(source_spelling(bytes,length,"unsafe_read")){return builtin_call_need(c,BuiltinCallNeed::UnsafeRead);}
        if(source_spelling(bytes,length,"ordinal")){return builtin_call_need(c,BuiltinCallNeed::Ordinal);}
        if(source_spelling(bytes,length,"index")){
            return builtin_call_need(c,facts.count!=0u64||facts.in_function!=0 ? BuiltinCallNeed::IndexScope : BuiltinCallNeed::Index);
        }
        if(source_spelling(bytes,length,"bind")||source_spelling(bytes,length,"barrier")||source_spelling(bytes,length,"group_barrier")
            ||source_spelling(bytes,length,"compact")||source_spelling(bytes,length,"stable_sort_by_key")||source_spelling(bytes,length,"ddx")||source_spelling(bytes,length,"ddy")
            ||impl_source_custom_reduce(bytes,length)!=0||c.collective==CollectiveForm::Reduce||c.collective==CollectiveForm::SegmentedReduce
            ||c.collective==CollectiveForm::Scan||c.collective==CollectiveForm::SegmentedScan){return builtin_call_need(c,BuiltinCallNeed::Unsupported);}
        AtomicBuiltin atomic=impl_source_atomic_name(bytes,length,false);
        if(atomic.kind==AtomicSourceKind::Store){return builtin_call_need(c,BuiltinCallNeed::AtomicStore);}
        if(atomic.kind!=AtomicSourceKind::Unknown){return BuiltinCallStep(c,BuiltinCallNeed::Atomic,atomic);}
        if(source_spelling(bytes,length,"tile_barrier")){return builtin_call_need(c,BuiltinCallNeed::TileBarrier);}
        if(facts.record==2){return builtin_call_need(c,BuiltinCallNeed::RecordValues);}
        if(facts.record==0){c.phase=2;return builtin_call_need(c,BuiltinCallNeed::RecordLookup);}
        return builtin_call_values(c,bytes,length);
    }
    if(c.phase==2){
        if(facts.present!=0){return builtin_call_need(c,BuiltinCallNeed::RecordExpression);}
        return builtin_call_values(c,bytes,length);
    }
    if(c.phase==4){
        if(facts.present==0){return builtin_call_need(c,BuiltinCallNeed::Empty);}
        c.phase=5;return builtin_call_need(c,BuiltinCallNeed::ArgumentValue);
    }
    if(c.phase==5){c.index+=1u64;c.phase=3;}
    if(c.index>=facts.count){return builtin_call_need(c,BuiltinCallNeed::ArgumentsComplete);}
    c.phase=4;return builtin_call_need(c,BuiltinCallNeed::Argument);
}
bool impl_atomic_order_allowed(AtomicSourceKind kind, u32 order, u32 failure) on cpu {
    // Compiler MemoryOrder encodes acquire in bit 0 and release in bit 1.
    if (kind == AtomicSourceKind::Load) { return (order & 2) == 0; }
    if (kind == AtomicSourceKind::Store) { return (order & 1) == 0; }
    return (failure & 2) == 0 && (failure & order) == failure;
}
SubgroupBuiltin impl_source_subgroup(address bytes, usize length) on cpu {
    if (source_spelling(bytes, length, "lane")) { return SubgroupBuiltin(SubgroupOperation::Lane, 0, SubgroupRule::Index); }
    if (source_spelling(bytes, length, "size")) { return SubgroupBuiltin(SubgroupOperation::Size, 0, SubgroupRule::Index); }
    if (source_spelling(bytes, length, "id")) { return SubgroupBuiltin(SubgroupOperation::Id, 0, SubgroupRule::Index); }
    if (source_spelling(bytes, length, "elect")) { return SubgroupBuiltin(SubgroupOperation::Elect, 0, SubgroupRule::Elect); }
    if (source_spelling(bytes, length, "any")) { return SubgroupBuiltin(SubgroupOperation::Any, 1, SubgroupRule::Vote); }
    if (source_spelling(bytes, length, "all")) { return SubgroupBuiltin(SubgroupOperation::All, 1, SubgroupRule::Vote); }
    if (source_spelling(bytes, length, "count")) { return SubgroupBuiltin(SubgroupOperation::Count, 1, SubgroupRule::VoteCount); }
    if (source_spelling(bytes, length, "prefix_count")) { return SubgroupBuiltin(SubgroupOperation::PrefixCount, 1, SubgroupRule::VoteCount); }
    if (source_spelling(bytes, length, "broadcast_first")) { return SubgroupBuiltin(SubgroupOperation::BroadcastFirst, 1, SubgroupRule::Transfer); }
    if (source_spelling(bytes, length, "shuffle")) { return SubgroupBuiltin(SubgroupOperation::Shuffle, 2, SubgroupRule::Transfer); }
    if (source_spelling(bytes, length, "shuffle_xor")) { return SubgroupBuiltin(SubgroupOperation::ShuffleXor, 2, SubgroupRule::Transfer); }
    if (source_spelling(bytes, length, "shuffle_up")) { return SubgroupBuiltin(SubgroupOperation::ShuffleUp, 2, SubgroupRule::Transfer); }
    if (source_spelling(bytes, length, "shuffle_down")) { return SubgroupBuiltin(SubgroupOperation::ShuffleDown, 2, SubgroupRule::Transfer); }
    if (source_spelling(bytes, length, "sum")) { return SubgroupBuiltin(SubgroupOperation::Sum, 1, SubgroupRule::Arithmetic); }
    if (source_spelling(bytes, length, "exclusive_sum")) { return SubgroupBuiltin(SubgroupOperation::ExclusiveSum, 1, SubgroupRule::Arithmetic); }
    if (source_spelling(bytes, length, "min")) { return SubgroupBuiltin(SubgroupOperation::Min, 1, SubgroupRule::Arithmetic); }
    if (source_spelling(bytes, length, "max")) { return SubgroupBuiltin(SubgroupOperation::Max, 1, SubgroupRule::Arithmetic); }
    if (source_spelling(bytes, length, "bit_and")) { return SubgroupBuiltin(SubgroupOperation::BitAnd, 1, SubgroupRule::Bits); }
    if (source_spelling(bytes, length, "bit_or")) { return SubgroupBuiltin(SubgroupOperation::BitOr, 1, SubgroupRule::Bits); }
    if (source_spelling(bytes, length, "bit_xor")) { return SubgroupBuiltin(SubgroupOperation::BitXor, 1, SubgroupRule::Bits); }
    if (source_spelling(bytes, length, "exclusive_bit_and")) { return SubgroupBuiltin(SubgroupOperation::ExclusiveBitAnd, 1, SubgroupRule::Bits); }
    if (source_spelling(bytes, length, "exclusive_bit_or")) { return SubgroupBuiltin(SubgroupOperation::ExclusiveBitOr, 1, SubgroupRule::Bits); }
    if (source_spelling(bytes, length, "exclusive_bit_xor")) { return SubgroupBuiltin(SubgroupOperation::ExclusiveBitXor, 1, SubgroupRule::Bits); }
    return SubgroupBuiltin(SubgroupOperation::Lane, 0, SubgroupRule::Unknown);
}
SubgroupResult impl_subgroup_result(SubgroupRule rule, address ty, cfn<u32,address,SubgroupFact> fact) on cpu
    requires nonzero(fact) {
    if (rule == SubgroupRule::Index) { return SubgroupResult::U32; }
    if (rule == SubgroupRule::Elect) { return SubgroupResult::Bool; }
    if (rule == SubgroupRule::Vote) { return SubgroupResult::PredicateBool; }
    if (rule == SubgroupRule::VoteCount) { return SubgroupResult::PredicateU32; }
    if (rule == SubgroupRule::Transfer) {
        return fact(ty, SubgroupFact::Shape) != 0 ? SubgroupResult::Operand : SubgroupResult::BadShape;
    }
    if (fact(ty, SubgroupFact::Numeric) == 0) { return SubgroupResult::BadShape; }
    if (rule == SubgroupRule::Bits && fact(ty, SubgroupFact::Integer) == 0) { return SubgroupResult::BadBits; }
    return SubgroupResult::Operand;
}
bool collective_prefix<const N:u32>(address bytes, usize length, read array<u8,N> expected, inout usize prefix) on cpu {
    if (length < usize(N) || !source_spelling(bytes, usize(N), expected)) { return false; }
    prefix = usize(N);
    return true;
}
CollectiveBuiltin impl_source_collective(address bytes, usize length) on cpu {
    usize prefix = usize(0);
    CollectiveForm form;
    if (collective_prefix(bytes, length, "tile_reduce_", prefix)) { form = CollectiveForm::TileReduce; }
    else if (collective_prefix(bytes, length, "tile_scan_exclusive_", prefix)) { form = CollectiveForm::TileScan; }
    else if (collective_prefix(bytes, length, "reduce_segmented_", prefix)) { form = CollectiveForm::SegmentedReduce; }
    else if (collective_prefix(bytes, length, "reduce_", prefix)) { form = CollectiveForm::Reduce; }
    else if (collective_prefix(bytes, length, "scan_segmented_exclusive_", prefix)) { form = CollectiveForm::SegmentedScan; }
    else if (collective_prefix(bytes, length, "scan_exclusive_", prefix)) { form = CollectiveForm::Scan; }
    else { return CollectiveBuiltin(CollectiveForm::Unknown, CollectiveOperator::Sum); }

    address suffix = unsafe_address(address_bits(bytes) + u64(prefix));
    usize size = length - prefix;
    CollectiveOperator operation;
    if (source_spelling(suffix, size, "sum")) { operation = CollectiveOperator::Sum; }
    else if (source_spelling(suffix, size, "min")) { operation = CollectiveOperator::Min; }
    else if (source_spelling(suffix, size, "max")) { operation = CollectiveOperator::Max; }
    else if (source_spelling(suffix, size, "bit_and")) { operation = CollectiveOperator::BitAnd; }
    else if (source_spelling(suffix, size, "bit_or")) { operation = CollectiveOperator::BitOr; }
    else if (source_spelling(suffix, size, "bit_xor")) { operation = CollectiveOperator::BitXor; }
    else { return CollectiveBuiltin(CollectiveForm::Unknown, CollectiveOperator::Sum); }
    return CollectiveBuiltin(form, operation);
}
bool impl_collective_accepts(CollectiveOperator operation, bool numeric, bool integer) on cpu {
    return numeric && (integer || operation == CollectiveOperator::Sum
        || operation == CollectiveOperator::Min || operation == CollectiveOperator::Max);
}
BuiltinValueCursor impl_builtin_value_start(address bytes,u64 length) on cpu {
 BuiltinValueKind kind=BuiltinValueKind::Other;
 if(source_spelling(bytes,length,"function_address")){kind=BuiltinValueKind::FunctionAddress;}
 else if(source_spelling(bytes,length,"unsafe_handle")){kind=BuiltinValueKind::UnsafeHandle;}
 else if(source_spelling(bytes,length,"unsafe_address")){kind=BuiltinValueKind::UnsafeAddress;}
 else if(source_spelling(bytes,length,"address_bits")){kind=BuiltinValueKind::AddressBits;}
 return BuiltinValueCursor(0,kind);
}
BuiltinValueStep builtin_values(BuiltinValueCursor cursor,BuiltinValueKind kind) on cpu {BuiltinValueCursor c=cursor;c.kind=kind;c.phase=20;return BuiltinValueStep(c,BuiltinValueNeed::Values,0);}
BuiltinValueStep impl_builtin_value_step(BuiltinValueCursor cursor,BuiltinValueFacts facts,address bytes,u64 length) on cpu {
 BuiltinValueCursor c=cursor;
 if(c.phase==0){if(c.kind!=BuiltinValueKind::Other){return builtin_values(c,c.kind);}c.phase=1;return BuiltinValueStep(c,BuiltinValueNeed::Type,0);}
 if(c.phase==1){if(facts.present!=0){return builtin_values(c,BuiltinValueKind::Type);}c.phase=2;return BuiltinValueStep(c,BuiltinValueNeed::Bitcast,0);}
 if(c.phase==2){if(facts.present!=0){return builtin_values(c,BuiltinValueKind::Bitcast);}c.phase=3;return BuiltinValueStep(c,BuiltinValueNeed::Math,0);}
 if(c.phase==3){if(facts.present!=0){return builtin_values(c,BuiltinValueKind::Math);}c.phase=4;return BuiltinValueStep(c,BuiltinValueNeed::Matrix,0);}
 if(c.phase==4){if(facts.present!=0){return builtin_values(c,BuiltinValueKind::Matrix);}c.phase=5;return BuiltinValueStep(c,BuiltinValueNeed::Geometry,0);}
 if(c.phase==5){if(facts.present!=0){return builtin_values(c,BuiltinValueKind::Geometry);}if(source_spelling(bytes,length,"clamp")){return builtin_values(c,BuiltinValueKind::Clamp);}return BuiltinValueStep(c,BuiltinValueNeed::Unknown,0);}
 if(c.phase==20){
  if(facts.present==0){return BuiltinValueStep(c,BuiltinValueNeed::Empty,0);}
  if(c.kind==BuiltinValueKind::FunctionAddress){if(facts.cpu==0){return BuiltinValueStep(c,BuiltinValueNeed::BadFunctionTarget,0);}if(facts.count!=1u64){return BuiltinValueStep(c,BuiltinValueNeed::BadFunctionCount,0);}c.phase=21;return BuiltinValueStep(c,BuiltinValueNeed::Pop,0);}
  if(c.kind==BuiltinValueKind::UnsafeHandle){if(facts.count!=1u64){return BuiltinValueStep(c,BuiltinValueNeed::BadHandleCount,0);}c.phase=23;return BuiltinValueStep(c,BuiltinValueNeed::Pop,0);}
  if(c.kind==BuiltinValueKind::UnsafeAddress||c.kind==BuiltinValueKind::AddressBits){if(facts.cpu==0){return BuiltinValueStep(c,BuiltinValueNeed::BadAddressTarget,0);}if(facts.count!=1u64){return BuiltinValueStep(c,BuiltinValueNeed::BadAddressCount,0);}c.phase=27;return BuiltinValueStep(c,BuiltinValueNeed::Pop,0);}
  if(c.kind==BuiltinValueKind::Type){return BuiltinValueStep(c,BuiltinValueNeed::Constructor,0);}
  if(c.kind==BuiltinValueKind::Bitcast){return BuiltinValueStep(c,BuiltinValueNeed::InvokeBitcast,0);}
  if(c.kind==BuiltinValueKind::Math){return BuiltinValueStep(c,BuiltinValueNeed::InvokeMath,0);}
  if(c.kind==BuiltinValueKind::Matrix){return BuiltinValueStep(c,BuiltinValueNeed::InvokeMatrix,0);}
  if(c.kind==BuiltinValueKind::Geometry){return BuiltinValueStep(c,BuiltinValueNeed::InvokeGeometry,0);}
  if(facts.count!=3u64){return BuiltinValueStep(c,BuiltinValueNeed::BadClampCount,0);}c.phase=30;return BuiltinValueStep(c,BuiltinValueNeed::ClampMax,0);
 }
 if(c.phase==21){c.phase=22;return BuiltinValueStep(c,BuiltinValueNeed::FunctionKind,0);}
 if(c.phase==22){if(facts.function==0){return BuiltinValueStep(c,BuiltinValueNeed::BadFunctionKind,0);}c.phase=40;return BuiltinValueStep(c,BuiltinValueNeed::FunctionToAddress,0);}
 if(c.phase==23){c.phase=24;return BuiltinValueStep(c,BuiltinValueNeed::RequireU64,0);}
 if(c.phase==24){c.phase=25;return BuiltinValueStep(c,BuiltinValueNeed::HandleLow,0);}
 if(c.phase==25){c.phase=26;return BuiltinValueStep(c,BuiltinValueNeed::HandleHigh,0);}
 if(c.phase==26){c.phase=40;u32 flags=0;if(facts.low_known!=0&&facts.high_known!=0){flags|=1;}if(facts.low_uniform!=0&&facts.high_uniform!=0){flags|=2;}return BuiltinValueStep(c,BuiltinValueNeed::HandlePackage,flags);}
 if(c.phase==27){c.phase=28;return BuiltinValueStep(c,c.kind==BuiltinValueKind::UnsafeAddress?BuiltinValueNeed::RequireU64:BuiltinValueNeed::RequireAddress,0);}
 if(c.phase==28){c.phase=40;return BuiltinValueStep(c,c.kind==BuiltinValueKind::UnsafeAddress?BuiltinValueNeed::RawToAddress:BuiltinValueNeed::AddressToBits,0);}
 if(c.phase==30){c.phase=40;return BuiltinValueStep(c,BuiltinValueNeed::ClampMin,0);}
 return BuiltinValueStep(c,BuiltinValueNeed::Complete,0);
}
FunctionFromAddressStep impl_function_from_address_step(FunctionFromAddressCursor cursor,FunctionFromAddressFacts facts) on cpu {
 FunctionFromAddressCursor c=cursor;
 if(c.phase==0){if(facts.cpu==0){return FunctionFromAddressStep(c,FunctionFromAddressNeed::BadTarget);}if(facts.explicit_type==0||facts.count!=1u64){return FunctionFromAddressStep(c,FunctionFromAddressNeed::BadArguments);}c.phase=1;return FunctionFromAddressStep(c,FunctionFromAddressNeed::Type);}
 if(c.phase==1){if(facts.function==0){return FunctionFromAddressStep(c,FunctionFromAddressNeed::BadSignature);}c.phase=2;return FunctionFromAddressStep(c,FunctionFromAddressNeed::Argument);}
 if(c.phase==2){if(facts.present==0){return FunctionFromAddressStep(c,FunctionFromAddressNeed::Empty);}c.phase=3;return FunctionFromAddressStep(c,FunctionFromAddressNeed::RequireAddress);}
 if(c.phase==3){c.phase=4;return FunctionFromAddressStep(c,FunctionFromAddressNeed::Retype);}
 return FunctionFromAddressStep(c,FunctionFromAddressNeed::Complete);
}
AtomicTargetPlan impl_atomic_target(u32 kind,u32 access,u32 indexed) on cpu {
    if(kind==1){return AtomicTargetPlan(AtomicLocation::Parameter,0);}
    if(access!=u32(Access::Atomic)){return AtomicTargetPlan(AtomicLocation::Invalid,0);}
    if(kind==2){return AtomicTargetPlan(indexed!=0 ? AtomicLocation::Array : AtomicLocation::Reference,1);}
    if(kind==3){return AtomicTargetPlan(indexed!=0 ? AtomicLocation::Array : AtomicLocation::Application,0);}
    if(kind==4){return AtomicTargetPlan(AtomicLocation::Data,0);}
    if(kind==5){return AtomicTargetPlan(AtomicLocation::Tile,0);}
    return AtomicTargetPlan(AtomicLocation::Invalid,0);
}
bool impl_atomic_scalar_supported(u32 scalar) on cpu {
    return scalar==1 || scalar==2 || scalar==4 || scalar==5;
}
AtomicOperationPlan impl_atomic_operation_plan(AtomicBuiltin builtin,usize count) on cpu {
    let kind=builtin.kind;
    let arity=count==usize(builtin.arity) ? AtomicArity::Valid
        : (kind==AtomicSourceKind::Store ? AtomicArity::Store : AtomicArity::Other);
    if (kind==AtomicSourceKind::Load) { return AtomicOperationPlan(arity,AtomicInputs::Load,0,1); }
    if (kind==AtomicSourceKind::Store) { return AtomicOperationPlan(arity,AtomicInputs::Store,1,0); }
    if (kind==AtomicSourceKind::CompareExchange) {
        return AtomicOperationPlan(arity,AtomicInputs::Compare,1,1);
    }
    let proof=u32(kind==AtomicSourceKind::Exchange || kind==AtomicSourceKind::Min || kind==AtomicSourceKind::Max);
    return AtomicOperationPlan(arity,AtomicInputs::Update,proof,1);
}
SubgroupBuiltin impl_source_subgroup_name(address bytes,usize length) on cpu {
 if(length>=9u64&&source_spelling(bytes,9u64,"subgroup_")){
  return impl_source_subgroup(unsafe_address(address_bits(bytes)+9u64),length-9u64);
 }
 return SubgroupBuiltin(SubgroupOperation::Lane,0,SubgroupRule::Unknown);
}
SubgroupInput impl_subgroup_input(SubgroupBuiltin builtin,usize count,bool gpu) on cpu {
    if(!gpu){return SubgroupInput::BadTarget;}
    if(count!=usize(builtin.arity)){return SubgroupInput::BadArity;}
    if(count==0u64){return SubgroupInput::None;}
    if(count==1u64){return SubgroupInput::Operand;}
    return SubgroupInput::Pair;
}
void impl_subgroup_emit(address operands,usize count,address context,
    cfn<void,address,usize,usize,bool> emit) on cpu requires nonzero(emit) {
    bool has_operand=address_bits(operands)!=0u64;
    usize index=0u64;
    while(index<count){
        usize input=has_operand
            ? unsafe_position<usize>(unsafe_address(address_bits(operands)+index*size_of<usize>()))
            : 0u64;
        emit(context,index,input,has_operand);
        index+=1u64;
    }
}
