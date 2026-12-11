module bootstrap.operation_observation;
import bootstrap.source_observation;

void ascii<const N:u32>(ArtifactSink sink,read array<u8,N> bytes) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(bytes[0]),u64(N));
}

void wide(ArtifactSink sink,u64 value) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(value),8u64);
}
void word(ArtifactSink sink,u64 number) on cpu requires nonzero(sink.append) {
    let value=u32(number);
    sink.append(sink.context,address_of(value),4u64);
}
void flag(ArtifactSink sink,bool present) on cpu requires nonzero(sink.append) {
    let value=u8(present ? 1 : 0);
    sink.append(sink.context,address_of(value),1u64);
}

u32 ir_record_kind(OperationNode kind) on cpu {
    if(kind==OperationNode::Origin){return 52;}
    if(kind==OperationNode::ForBound){return 53;}
    if(kind==OperationNode::ForIteration){return 54;}
    if(kind==OperationNode::ReuseInput){return 55;}
    if(kind==OperationNode::LocalRead){return 56;}
    if(kind==OperationNode::IndexedRead){return 57;}
    if(kind==OperationNode::InputRead){return 58;}
    if(kind==OperationNode::ReductionInput){return 59;}
    if(kind==OperationNode::Eliminated){return 60;}
    if(kind==OperationNode::Interval){return 61;}
    if(kind==OperationNode::Generated){return 62;}
    return 63;
}

u32 anchor_variant(u32 shape) on cpu {
    if(shape==144){return 0;}
    if(shape==171){return 29;}
    if(shape<171){return shape-159;}
    return shape-160;
}

u32 ir_slot(OperationNode kind,u32 variant,u32 column) on cpu {
    if(kind==OperationNode::Eliminated){
        return variant==0 ? column : column+1;
    }
    if(kind==OperationNode::Anchor){
        if(variant==5||variant==6||variant==8||variant==9){return column+1;}
        if(variant==14||variant==16){return column>=5 ? column+1 : column;}
        if(variant==15){return column>=7 ? column+1 : column;}
        if(variant==17){return column>=4 ? column+1 : column;}
        if(variant==18){
            if(column>=10){return column+3;}
            if(column>=3){return column+2;}
            return column;
        }
        if(variant==19){
            if(column>=11){return column+3;}
            if(column>=3){return column+2;}
            return column;
        }
        if(variant==28&&column==2){return 1;}
    }
    return column;
}

void write_scalar_field(IrValue value,OperationNode kind,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(sink.append) {
    if(kind==OperationNode::Wide||kind==OperationNode::Bits){wide(sink,value.word);return;}
    if(kind==OperationNode::Flag){flag(sink,value.word!=0u64);return;}
    if(kind==OperationNode::Text){
        wide(sink,value.word);
        sink.append(sink.context,value.data,value.word);
        return;
    }
    if(kind==OperationNode::Word||u32(kind)>=u32(OperationNode::Scalar)){word(sink,value.word);return;}
    if(kind==OperationNode::Definition){write_source_fact(SourceFactKind::Definition,value.data,host.ir,sink);return;}
    if(kind==OperationNode::Declaration){write_source_fact(SourceFactKind::Declaration,value.data,host.ir,sink);return;}
    write_source_fact(SourceFactKind::Site,value.data,host.ir,sink);
}

bool is_nested_record(OperationNode kind) on cpu {
    return u32(kind)>=u32(OperationNode::Origin)&&u32(kind)<=u32(OperationNode::Eliminated);
}

extern "C" bool selects_operation(u64 start,u64 end,OperationSelection selection) on cpu {
    if(selection.enabled==0){return true;}
    let first=start>selection.start ? start : selection.start;
    let last=end<selection.end ? end : selection.end;
    return first<last;
}
extern "C" void operation_range_prefix(u64 start,u64 end,bool nested,ArtifactSink sink) on cpu
    requires nonzero(sink.append) {
    ascii(sink,"{\"start_byte\":");
    decimal(sink,start);
    ascii(sink,",\"end_byte\":");
    decimal(sink,end);
    ascii(sink,",\"byte_length\":");
    decimal(sink,end-start);
    ascii(sink,",\"includes_nested_operations\":");
    if(nested){ascii(sink,"true");}
    else{ascii(sink,"false");}
    ascii(sink,",\"origin\":");
}
extern "C" void report_original_operations(OperationRanges ranges,OperationSelection selection,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(ranges.range)
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw)
    requires nonzero(host.ir.ir.inspect) requires nonzero(host.ir.instruction)
    requires nonzero(sink.append) {
    ascii(sink,"[");
    u64 at=0u64;
    bool separated=false;
    while(at<ranges.count){
        let range=ranges.range(ranges.context,at);
        if(selects_operation(range.start,range.end,selection)){
            if(separated){ascii(sink,",");}
            separated=true;
            operation_range_prefix(range.start,range.end,range.nested!=0,sink);
            write_report(IrValue(range.origin,0u64,0u64,ValueKind::Record,52),IrSink(sink.context,sink.append),host.ir);
            ascii(sink,"}");
        }
        at+=1u64;
    }
    ascii(sink,"]");
}

OperationLayout layout<const N:u32>(read array<OperationColumn,N> fields) on cpu {
    let empty=OperationColumn(OperationNode::Word,Cardinality::One,OperationMember::SourceSite);
    OperationLayout output=OperationLayout(array<OperationColumn,18>(empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty,empty),N);
    let memory=address_of(output.fields[0]);
    for(i in 0..N){
        let offset=u64(i)*size_of<OperationColumn>();
        unsafe_position<OperationColumn>(unsafe_address(address_bits(memory)+offset))=fields[i];
    }
    return output;
}

OperationLayout anchor_layout(u32 variant) on cpu {
    if(variant==0){return layout(array<OperationColumn,1>(
        OperationColumn(OperationNode::Site, Cardinality::One, OperationMember::Site)
    ));} // Syntax
    if(variant==1){return layout(array<OperationColumn,1>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Sample)
    ));} // CpuTextureSample
    if(variant==2){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Definition, Cardinality::Maybe, OperationMember::Definition),
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Instance)
    ));} // Definition
    if(variant==3){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Quotient),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Remainder)
    ));} // IntegerDivisionPair
    if(variant==4){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained),
        OperationColumn(OperationNode::ReuseInput, Cardinality::Many, OperationMember::Reused)
    ));} // ExpressionReuse
    if(variant==5){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained),
        OperationColumn(OperationNode::LocalRead, Cardinality::Many, OperationMember::Reads)
    ));} // LocalReadForward
    if(variant==6){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained),
        OperationColumn(OperationNode::IndexedRead, Cardinality::Many, OperationMember::Reads)
    ));} // IndexedStoreReadForward
    if(variant==7){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Reused)
    ));} // IndexedReadReuse
    if(variant==8){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained),
        OperationColumn(OperationNode::InputRead, Cardinality::Many, OperationMember::Inputs)
    ));} // LocalInputForward
    if(variant==9){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained),
        OperationColumn(OperationNode::ReductionInput, Cardinality::Many, OperationMember::Inputs)
    ));} // ReductionInputForward
    if(variant==10){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained),
        OperationColumn(OperationNode::Eliminated, Cardinality::Many, OperationMember::Operations)
    ));} // EliminatedOperations
    if(variant==11){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Stages)
    ));} // EmptyMapRemoval
    if(variant==12){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained),
        OperationColumn(OperationNode::Division, Cardinality::Many, OperationMember::InputResults),
        OperationColumn(OperationNode::Division, Cardinality::Many, OperationMember::OutputResults)
    ));} // IntegerDivisionResultPrune
    if(variant==13){return layout(array<OperationColumn,4>(
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained),
        OperationColumn(OperationNode::Partition, Cardinality::One, OperationMember::Partition),
        OperationColumn(OperationNode::Uniform, Cardinality::One, OperationMember::Operation),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::UniformOperandCount)
    ));} // ReductionUniformExtract
    if(variant==14){return layout(array<OperationColumn,7>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Unary, Cardinality::One, OperationMember::Operation),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::Scalar),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::InputBits),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::ResultBits),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount)
    ));} // UnaryConstantFold
    if(variant==15){return layout(array<OperationColumn,14>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Operation),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::Scalar),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::ResultScalar),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::LeftBits),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::RightBits),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::ResultBits),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::LeftComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::LeftComponentCount),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::RightComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::RightComponentCount),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained)
    ));} // BinaryConstantFold
    if(variant==16){return layout(array<OperationColumn,7>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::SourceScalar),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::TargetScalar),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::InputBits),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::ResultBits),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount)
    ));} // CastConstantFold
    if(variant==17){return layout(array<OperationColumn,6>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::SourceScalar),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::TargetScalar),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::Bits),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount)
    ));} // BitcastConstantFold
    if(variant==18){return layout(array<OperationColumn,16>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Operation),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::Scalar),
        OperationColumn(OperationNode::Interval, Cardinality::Many, OperationMember::LeftRanges),
        OperationColumn(OperationNode::Interval, Cardinality::Many, OperationMember::RightRanges),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::LeftConstantPresent),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::RightConstantPresent),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::SameValue),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::ResultBits),
        OperationColumn(OperationNode::Basis, Cardinality::One, OperationMember::Basis),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::LeftComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::LeftComponentCount),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::RightComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::RightComponentCount),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount)
    ));} // MinmaxKnownValue
    if(variant==19){return layout(array<OperationColumn,18>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Operation),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::Scalar),
        OperationColumn(OperationNode::Interval, Cardinality::MaybeMany, OperationMember::LeftRanges),
        OperationColumn(OperationNode::Interval, Cardinality::MaybeMany, OperationMember::RightRanges),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::LeftConstantPresent),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::RightConstantPresent),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::SameValue),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::ResultBits),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::FalsePossible),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::TruePossible),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::LeftComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::LeftComponentCount),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::RightComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::RightComponentCount),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained)
    ));} // ComparisonKnownValue
    if(variant==20){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Definition, Cardinality::Maybe, OperationMember::Definition),
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Constant),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Operations)
    ));} // ModuleConstantEvaluation
    if(variant==21){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Operations)
    ));} // StageConstantEvaluation
    if(variant==22){return layout(array<OperationColumn,7>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Condition),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::Value),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Evaluation),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::Returned),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Stages),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Calls),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained)
    ));} // StageIfSelection
    if(variant==23){return layout(array<OperationColumn,6>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Statement),
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Counter),
        OperationColumn(OperationNode::ForBound, Cardinality::One, OperationMember::First),
        OperationColumn(OperationNode::ForBound, Cardinality::One, OperationMember::Last),
        OperationColumn(OperationNode::ForIteration, Cardinality::Many, OperationMember::Iterations),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained)
    ));} // StageForExpansion
    if(variant==24){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Anchor, Cardinality::Maybe, OperationMember::Context),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Expansion)
    ));} // DomainEntry
    if(variant==25){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Reference),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Retained)
    ));} // StageConstantReference
    if(variant==26){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Call),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Evaluation)
    ));} // DomainCallLiteral
    if(variant==27){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Declaration, Cardinality::One, OperationMember::Declaration),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained)
    ));} // DeclarationReference
    if(variant==28){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Declaration, Cardinality::One, OperationMember::Declaration),
        OperationColumn(OperationNode::Span, Cardinality::One, OperationMember::Span),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Retained)
    ));} // ContractCondition
    return layout(array<OperationColumn,1>(
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Stages)
    )); // StageFusion
}

OperationLayout eliminated_layout(u32 variant) on cpu {
    if(variant==0){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Scalar, Cardinality::Many, OperationMember::ResultTypes),
        OperationColumn(OperationNode::Division, Cardinality::MaybeMany, OperationMember::IntegerDivisionResults),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Origin)
    ));} // ValueResults
    if(variant==1){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::Scalar),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Origin)
    ));} // DirectPrivateWrite
    return layout(array<OperationColumn,5>(
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentCount),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::IndexType),
        OperationColumn(OperationNode::Word, Cardinality::One, OperationMember::ByteOffset),
        OperationColumn(OperationNode::Scalar, Cardinality::One, OperationMember::Scalar),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Origin)
    )); // IndexedPrivateWrite
}

extern "C" OperationLayout operation_layout(OperationNode kind,u32 variant) on cpu {
    if(kind==OperationNode::Anchor){return anchor_layout(variant);}
    if(kind==OperationNode::Eliminated){return eliminated_layout(variant);}
    if(kind==OperationNode::Origin){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::SourceSite),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::GeneratedOrigin)
    ));}
    if(kind==OperationNode::Generated){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Text, Cardinality::One, OperationMember::Reason),
        OperationColumn(OperationNode::Anchor, Cardinality::Maybe, OperationMember::Trigger)
    ));}
    if(kind==OperationNode::Range){return layout(array<OperationColumn,4>(
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::Start),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::End),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::IncludesNestedOperations),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Origin)
    ));}
    if(kind==OperationNode::ForBound){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Site, Cardinality::Maybe, OperationMember::Expression),
        OperationColumn(OperationNode::Word, Cardinality::One, OperationMember::Value),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Evaluation)
    ));}
    if(kind==OperationNode::ForIteration){return layout(array<OperationColumn,5>(
        OperationColumn(OperationNode::Word, Cardinality::One, OperationMember::Index),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::Returned),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Stages),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Calls),
        OperationColumn(OperationNode::Generated, Cardinality::Maybe, OperationMember::Expansion)
    ));}
    if(kind==OperationNode::ReuseInput){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Reuse, Cardinality::One, OperationMember::Result),
        OperationColumn(OperationNode::Flag, Cardinality::One, OperationMember::PairedInput),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Origin)
    ));}
    if(kind==OperationNode::LocalRead){return layout(array<OperationColumn,4>(
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ResultIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ResultCount),
        OperationColumn(OperationNode::Reuse, Cardinality::One, OperationMember::Result),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Origin)
    ));}
    if(kind==OperationNode::IndexedRead){return layout(array<OperationColumn,5>(
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ResultIndex),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ResultCount),
        OperationColumn(OperationNode::Reuse, Cardinality::One, OperationMember::Result),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Store),
        OperationColumn(OperationNode::Origin, Cardinality::One, OperationMember::Read)
    ));}
    if(kind==OperationNode::InputRead){return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::InputIndex),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Reads)
    ));}
    if(kind==OperationNode::ReductionInput){return layout(array<OperationColumn,3>(
        OperationColumn(OperationNode::Role, Cardinality::One, OperationMember::Role),
        OperationColumn(OperationNode::Wide, Cardinality::One, OperationMember::ComponentIndex),
        OperationColumn(OperationNode::Origin, Cardinality::Many, OperationMember::Reads)
    ));}
    return layout(array<OperationColumn,2>(
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::LowerBits),
        OperationColumn(OperationNode::Bits, Cardinality::One, OperationMember::UpperBits)
    ));
}

void write_operation_record(address node,OperationNode kind,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span) requires nonzero(sink.append) {
    let projected=host.ir.project(IrValue(node,0u64,0u64,ValueKind::Record,ir_record_kind(kind)));
    u32 variant=0;
    if(kind==OperationNode::Anchor){
        variant=anchor_variant(projected.shape);
        word(sink,u64(variant));
    }else if(kind==OperationNode::Eliminated){
        variant=projected.shape-155;
        word(sink,u64(variant));
    }
    let layout=operation_layout(kind,variant);
    let memory=address_of(layout.fields[0]);
    let values=address_of(projected.values[0]);
    u32 column=0;
    while(column<layout.count){
        let offset=u64(column)*size_of<OperationColumn>();
        let next=unsafe_position<OperationColumn>(unsafe_address(address_bits(memory)+offset));
        let slot=ir_slot(kind,variant,column);
        let field=unsafe_position<IrValue>(unsafe_address(address_bits(values)+u64(slot)*size_of<IrValue>()));
        column+=1;
        let col=column-1;
        if(kind==OperationNode::Generated&&col==0){
            write_generation_reason_wire(u32(field.word),IrSink(sink.context,sink.append));
            continue;
        }
        if(kind==OperationNode::ReuseInput&&col==1){
            flag(sink,field.word==2u64);
            continue;
        }
        if(kind==OperationNode::Anchor&&variant==0){
            write_source_site_row(projected,host.ir,sink);
            continue;
        }
        if(kind==OperationNode::Anchor&&variant==28&&col==1){
            host.span(node,sink);
            continue;
        }
        if(next.count==Cardinality::Maybe||next.count==Cardinality::MaybeMany){
            bool present=field.kind!=ValueKind::Null&&field.kind!=ValueKind::Missing;
            flag(sink,present);
            if(!present){continue;}
        }
        if(next.count==Cardinality::Many||next.count==Cardinality::MaybeMany){
            wide(sink,field.word);
            u64 index=0u64;
            while(index<field.word){
                address item=unsafe_address(address_bits(field.data)+index*field.detail);
                if(field.kind==ValueKind::LabelList){
                    u32 tag=field.detail==1u64 ? u32(unsafe_position<u8>(item)) : unsafe_position<u32>(item);
                    word(sink,u64(tag));
                }else{
                    write_operation_record(item,next.kind,host,sink);
                }
                index+=1u64;
            }
        }else if(is_nested_record(next.kind)){
            write_operation_record(field.data,next.kind,host,sink);
        }else{
            write_scalar_field(field,next.kind,host,sink);
        }
    }
}

extern "C" void write_operation_origin(address origin,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span) requires nonzero(sink.append) {
    write_operation_record(origin,OperationNode::Origin,host,sink);
}

extern "C" void write_operation_range(OriginalOperationRange range,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.ir.project) requires nonzero(host.ir.visit) requires nonzero(host.ir.raw) requires nonzero(host.span) requires nonzero(sink.append) {
    wide(sink,range.start);
    wide(sink,range.end);
    flag(sink,range.nested!=0);
    write_operation_record(range.origin,OperationNode::Origin,host,sink);
}

extern "C" AnchorLocation anchor_location(address anchor,OperationHost host) on cpu
    requires nonzero(host.ir.project) {
    address current=anchor;
    while (current!=address()) {
        let fields=host.ir.project(IrValue(current,0u64,0u64,ValueKind::Record,63));
        let tag=anchor_variant(fields.shape);
        let first=anchor_layout(tag).fields[0];
        if (first.member==OperationMember::Context) {
            let v=fields.values[0];
            current=v.kind==ValueKind::Null ? address() : v.data;
            continue;
        }
        if (tag==0) {
            return AnchorLocation(address(),current,address(),address(),0u64,0);
        }
        if (first.kind==OperationNode::Site) {
            let v=fields.values[0];
            return AnchorLocation(v.kind==ValueKind::Null ? address() : v.data,address(),address(),address(),0u64,0);
        }
        if (first.member==OperationMember::Sample) {
            let sample=fields.values[0].data;
            let origin=host.ir.project(IrValue(sample,0u64,0u64,ValueKind::Record,52));
            let site=origin.values[0];
            return AnchorLocation(site.kind==ValueKind::Null ? address() : site.data,address(),address(),address(),0u64,0);
        }
        if (first.member==OperationMember::Definition) {
            let def=fields.values[0];
            let inst=fields.values[1];
            return AnchorLocation(address(),address(),
                def.kind==ValueKind::Null ? address() : def.data,
                inst.data,inst.word,inst.kind==ValueKind::Text ? 1 : 0);
        }
        break;
    }
    return AnchorLocation(address(),address(),address(),address(),0u64,0);
}

