module bootstrap.operation_observation;
import codec.ir_inspection;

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

void write_value(OperationValue value,OperationNode kind,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.item)
    requires nonzero(host.source) requires nonzero(sink.append) {
    if(kind==OperationNode::Wide||kind==OperationNode::Bits){wide(sink,value.number);return;}
    if(kind==OperationNode::Flag){flag(sink,value.number!=0u64);return;}
    if(kind==OperationNode::Text){
        wide(sink,value.count);
        sink.append(sink.context,value.data,value.count);
        return;
    }
    if(kind==OperationNode::Word||u32(kind)>=u32(OperationNode::Scalar)){word(sink,value.number);return;}
    if(u32(kind)>=u32(OperationNode::Definition)){host.source(value.data,kind,sink);return;}
    write_operation_material(value.data,kind,host,sink);
}

void write_column(address node,OperationNode parent,u32 column,
    OperationNode kind,Cardinality count,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.item)
    requires nonzero(host.source) requires nonzero(sink.append) {
    let field=host.field(node,parent,column);
    if(parent==OperationNode::Generated&&column==0){
        let name=generation_reason_name(u32(field.number));
        wide(sink,name.bytes);
        sink.append(sink.context,name.data,name.bytes);
        return;
    }
    if(count==Cardinality::Maybe||count==Cardinality::MaybeMany){
        flag(sink,field.present!=0);
        if(field.present==0){return;}
    }
    if(count==Cardinality::Many||count==Cardinality::MaybeMany){
        wide(sink,field.count);
        u64 index=0u64;
        while(index<field.count){
            write_value(host.item(field.data,kind,index),kind,host,sink);
            index+=1u64;
        }
    }else{write_value(field,kind,host,sink);}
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
    requires nonzero(ranges.range) requires nonzero(host.json) requires nonzero(sink.append) {
    ascii(sink,"[");
    u64 at=0u64;
    bool separated=false;
    while(at<ranges.count){
        let range=ranges.range(ranges.context,at);
        if(selects_operation(range.start,range.end,selection)){
            if(separated){ascii(sink,",");}
            separated=true;
            operation_range_prefix(range.start,range.end,range.nested!=0,sink);
            host.json(range.origin,sink);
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

extern "C" void write_operation_material(address node,OperationNode kind,OperationHost host,ArtifactSink sink) on cpu
    requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.item)
    requires nonzero(host.source) requires nonzero(sink.append) {
    u32 variant=0;
    if(kind==OperationNode::Anchor||kind==OperationNode::Eliminated){
        variant=host.variant(node,kind);
        word(sink,u64(variant));
    }
    let layout=operation_layout(kind,variant);
    let memory=address_of(layout.fields[0]);
    u32 column=0;
    while(column<layout.count){
        let offset=u64(column)*size_of<OperationColumn>();
        let next=unsafe_position<OperationColumn>(unsafe_address(address_bits(memory)+offset));
        write_column(node,kind,column,next.kind,next.count,host,sink);
        column+=1;
    }
}

extern "C" AnchorLocation anchor_location(address anchor,OperationHost host) on cpu
    requires nonzero(host.field) requires nonzero(host.variant) {
    address current=anchor;
    let empty=OperationValue(address(),0u64,0u64,0);
    while (current!=address()) {
        let tag=host.variant(current,OperationNode::Anchor);
        let first=operation_layout(OperationNode::Anchor,tag).fields[0];
        if (first.member==OperationMember::Context) {
            current=host.field(current,OperationNode::Anchor,0).data;
            continue;
        }
        if (first.kind==OperationNode::Site) {
            return AnchorLocation(host.field(current,OperationNode::Anchor,0).data,address(),empty);
        }
        if (first.member==OperationMember::Sample) {
            let sample=host.field(current,OperationNode::Anchor,0).data;
            return AnchorLocation(host.field(sample,OperationNode::Origin,0).data,address(),empty);
        }
        if (first.member==OperationMember::Definition) {
            let origin=host.field(current,OperationNode::Anchor,0).data;
            return AnchorLocation(address(),origin,host.field(current,OperationNode::Anchor,1));
        }
        break;
    }
    return AnchorLocation(address(),address(),empty);
}

