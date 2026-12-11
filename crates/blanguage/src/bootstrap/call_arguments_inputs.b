module bootstrap.call_arguments_inputs;

bool retained_consumer(CallAccess access,ArgumentKind kind,u32 scoped_dataset) on cpu {
 if(access==CallAccess::Value){return kind==ArgumentKind::Data||kind==ArgumentKind::OwnedValue;}
 return writes(access)&&(kind==ArgumentKind::OwnedReference||kind==ArgumentKind::BorrowedData
  ||kind==ArgumentKind::Data||scoped_dataset!=0);
}
SourceStep source_step(SourceNeed need) on cpu {
    return SourceStep(need, Optional<Text>(0, Text(0, bootstrap.ast_storage::Span(0u64, 0u64))));
}
SourceStep impl_lower_source(inout SourcePhase phase, Parameter parameter,SignatureNode source,SourceFacts facts) on cpu {
    if (phase == SourcePhase::Dataset) {
        if (facts.continuing != 0) {
            return source_step(facts.present != 0 ? SourceNeed::ReturnDataset : SourceNeed::MissingDataset);
        }
        return source_step(SourceNeed::Done);
    }
    if (phase == SourcePhase::Reference) {
        if (facts.present != 0) { return source_step(SourceNeed::Done); }
        phase = SourcePhase::DatasetReference;
        return source_step(SourceNeed::DatasetReference);
    }
    if (phase == SourcePhase::DatasetReference) {
        return source_step(facts.present != 0 ? SourceNeed::Done : SourceNeed::Scoped);
    }
    if (phase == SourcePhase::Read || phase == SourcePhase::Value) {
        if (facts.continuing != 0) {
            if (facts.present == 0) { return source_step(SourceNeed::MissingValue); }
            return source_step(phase == SourcePhase::Value ? SourceNeed::ReturnValue : SourceNeed::ReturnRead);
        }
        return source_step(SourceNeed::Done);
    }

    if (parameter.form == DeclaredArgumentForm::Acceleration) {
        return SourceStep(SourceNeed::Acceleration, source_argument_name(source,false));
    }
    if (parameter.form == DeclaredArgumentForm::Texture) { return source_step(SourceNeed::Texture); }
    if (parameter.form == DeclaredArgumentForm::Dataset) {
        if (parameter.access == CallAccess::Value) {
            phase = SourcePhase::Dataset;
            return source_step(SourceNeed::Dataset);
        }
        phase = SourcePhase::Reference;
        return source_step(SourceNeed::ApplicationReference);
    }
    if (parameter.form == DeclaredArgumentForm::Tile) { return source_step(SourceNeed::Tile); }
    if (parameter.access == CallAccess::Atomic) { return source_step(SourceNeed::Atomic); }
    if (writes(parameter.access)) { return source_step(SourceNeed::Mutable); }
    if (parameter.access == CallAccess::Read) {
        phase = SourcePhase::Read;
        return source_step(SourceNeed::Read);
    }
    phase = SourcePhase::Value;
    return source_step(SourceNeed::Value);
}
bool scoped_argument(ArgumentFacts argument) on cpu {
    return argument.kind == ArgumentKind::Scoped || (argument.kind == ArgumentKind::OwnedReference && argument.owner != 0);
}
void hold_argument(BuildCursor cursor, address context, BuildHost host) on cpu requires nonzero(host.apply) {
    ArgumentFacts argument = cursor.argument.argument;
    CallAccess access = cursor.parameter.access;
    if (argument.kind == ArgumentKind::BorrowedData) { host.apply(context, BuildAction::HoldDataReference, cursor.index); }
    else if (argument.kind == ArgumentKind::Reference) { host.apply(context, BuildAction::HoldReference, cursor.index); }
    else if (argument.kind == ArgumentKind::Atomic && argument.application_element != 0) {
        host.apply(context, BuildAction::HoldAtomic, cursor.index);
    }
    else if (argument.kind == ArgumentKind::Value && cursor.argument.value_borrows != 0) {
        host.apply(context, BuildAction::HoldValue, cursor.index);
    }
    else if (argument.kind == ArgumentKind::OwnedValue) { host.apply(context, BuildAction::HoldOwnedValue, cursor.index); }
    else if (argument.kind == ArgumentKind::OwnedReference) {
        if (access == CallAccess::Read) { host.apply(context, BuildAction::HoldOwnedReference, cursor.index); }
        else if (argument.owner != 0) { host.apply(context, BuildAction::Existing, cursor.index); }
        else { host.apply(context, BuildAction::HoldOwnedBorrow, cursor.index); }
    }
    else if (argument.kind == ArgumentKind::Data && access == CallAccess::Value) {
        host.apply(context, BuildAction::HoldData, cursor.index);
    }
    else if (argument.kind == ArgumentKind::Scoped) { host.apply(context, BuildAction::Existing, cursor.index); }
}
BuildNeed impl_build_arguments(inout BuildCursor cursor, u64 count, u64 parameters, u32 lowered,
    address context, BuildHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.append)
    requires nonzero(host.apply) requires nonzero(host.held) {
    if (cursor.phase == BuildPhase::Start && count != parameters) { return BuildNeed::CountMismatch; }
    if (cursor.phase == BuildPhase::Lowered) {
        if (lowered == 0) {
            host.apply(context, BuildAction::Abandon, 0u64);
            return BuildNeed::Empty;
        }
        cursor.argument = host.append(context);
        ArgumentFacts argument = cursor.argument.argument;
        Parameter formal = cursor.parameter;
        if (retained_consumer(formal.access, argument.kind, argument.scoped_dataset)) { cursor.retains = 1; }
        if (formal.form == DeclaredArgumentForm::Dataset && argument.kind == ArgumentKind::BorrowedData) {
            if (formal.access == CallAccess::Write ||
                (formal.access == CallAccess::InOut && cursor.declares_output != 0)) {
                cursor.phase = BuildPhase::Output;
                return BuildNeed::PrepareOutput;
            }
        }
    }
    if (cursor.phase != BuildPhase::Start) {
        if (cursor.phase != BuildPhase::Reference && cursor.argument.argument.kind == ArgumentKind::Reference) {
            if (reads(cursor.parameter.access)) {
                cursor.phase = BuildPhase::Reference;
                return BuildNeed::ReadReference;
            }
            host.apply(context, BuildAction::ClearReference, cursor.index);
        }
        hold_argument(cursor, context, host);
        cursor.index += 1u64;
    }
    if (cursor.index < count) {
        BuildBefore next = host.before(context, cursor.index);
        cursor.parameter = next.parameter;
        cursor.declares_output = next.declares_output;
        cursor.phase = BuildPhase::Lowered;
        return BuildNeed::Lower;
    }

    u64 slot = 0u64;
    while (true) {
        HeldSlot entry = host.held(context, slot);
        if (entry.present == 0) { break; }
        if (!scoped_argument(entry.argument)) {
            BuildAction action = entry.argument.kind == ArgumentKind::OwnedReference ?
                BuildAction::Discard : BuildAction::Restore;
            host.apply(context, action, slot);
        }
        slot += 1u64;
    }
    host.apply(context, BuildAction::After, 0u64);
    return cursor.retains != 0 ? BuildNeed::Retained : BuildNeed::Ready;
}
u32 impl_retain_arguments(inout u32 collected, u64 count, address context, RetainHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.apply) requires nonzero(host.next) {
    if (collected == 0) {
        u64 index = 0u64;
        while (index < count) {
            CheckInput item = host.inspect(context, index);
            if (scoped_argument(item.argument)) { host.apply(context, RetainAction::Scoped, index); }
            if (writes(item.access)) {
                if (item.argument.kind == ArgumentKind::OwnedReference) { host.apply(context, RetainAction::TransferOwned, index); }
                else if (item.argument.kind == ArgumentKind::BorrowedData) { host.apply(context, RetainAction::TransferData, index); }
            }
            index += 1u64;
        }
        collected = 1;
    }
    RetainEnvironment next = host.next(context);
    while (next == RetainEnvironment::Scoped) { next = host.next(context); }
    if (next == RetainEnvironment::Read) { return 1; }
    u64 index = 0u64;
    while (index < count) {
        if (host.inspect(context, index).argument.kind == ArgumentKind::Reference) { host.apply(context, RetainAction::Reference, index); }
        index += 1u64;
    }
    return 0;
}
u32 check_resources(address context, CheckHost host, CheckInput input, u64 index, CheckAction list, CheckAction item) on cpu requires nonzero(host.apply) {
    u64 length = host.apply(context, list, index, 0u64, input.access).count;
    u64 part = 0u64;
    while (part < length) {
        if (host.apply(context, item, index, part, input.access).ok == 0) { return 0; }
        part += 1u64;
    }
    return 1;
}
u32 check_dataset(address context, CheckHost host, CheckInput input, u64 index) on cpu requires nonzero(host.apply) {
    CallAccess access = input.access;
    if (host.apply(context, CheckAction::Tasks, index, 0u64, access).count != 0) {
        if (host.apply(context, CheckAction::TaskPosition, index, 0u64, access).ok == 0) { return 0; }
    }
    if (writes(access)) {
        if (host.apply(context, CheckAction::DataSources, index, 0u64, access).ok == 0) { return 0; }
        if (check_resources(context, host, input, index, CheckAction::ResourcePaths, CheckAction::FieldResource) == 0) { return 0; }
    }
    u64 part = 0u64;
    while (part < input.argument.sources) {
        if (host.apply(context, CheckAction::ReferenceSource, index, part, access).ok == 0) { return 0; }
        part += 1u64;
    }
    return 1;
}
CheckNeed impl_check_arguments(inout CheckCursor cursor, u64 count, address context, CheckHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.apply) {
    if (cursor.phase == CheckPhase::Start) {
        u64 index = 0u64;
        while (index < count) {
            CheckInput input = host.inspect(context, index);
            if (input.access == CallAccess::Value) {
                if (input.argument.kind == ArgumentKind::Data &&
                    host.apply(context, CheckAction::OwnedData, index, 0u64, input.access).ok == 0) {
                    return CheckNeed::Failed;
                }
                if (input.argument.kind == ArgumentKind::OwnedValue &&
                    check_resources(context, host, input, index, CheckAction::OwnedResources, CheckAction::OwnedResource) == 0) {
                    return CheckNeed::Failed;
                }
            }
            index += 1u64;
        }
        host.apply(context, CheckAction::Invocation, 0u64, 0u64, CallAccess::Value);
        cursor.phase = CheckPhase::Arguments;
    }
    while (cursor.index < count) {
        u64 index = cursor.index;
        if (cursor.phase != CheckPhase::Place) { cursor.input = host.inspect(context, index); }
        CheckInput input = cursor.input;
        ArgumentFacts argument = input.argument;
        CallAccess access = input.access;
        if (cursor.phase == CheckPhase::Place) {
            if (argument.application_element != 0) {
                if (host.apply(context, CheckAction::PlaceIdentity, index, 0u64, access).ok == 0) { return CheckNeed::Failed; }
                u64 part = 0u64;
                while (part < argument.sources) {
                    if (host.apply(context, CheckAction::PlaceSource, index, part, access).ok == 0) { return CheckNeed::Failed; }
                    part += 1u64;
                }
            }
            cursor.phase = CheckPhase::Arguments;
        }
        else {
            if (argument.kind == ArgumentKind::OwnedReference && writes(access)) {
                if (check_resources(context, host, input, index, CheckAction::MutableResources, CheckAction::MutableResource) == 0) {
                    return CheckNeed::Failed;
                }
            }
            if (argument.kind == ArgumentKind::BorrowedData && check_dataset(context, host, input, index) == 0) {
                return CheckNeed::Failed;
            }
            if (argument.kind == ArgumentKind::Reference || argument.kind == ArgumentKind::Atomic) {
                cursor.phase = CheckPhase::Place;
                return CheckNeed::Place;
            }
        }
        if (access != CallAccess::Value && (argument.kind == ArgumentKind::Data || argument.scoped_dataset != 0)) {
            if (writes(access) && host.apply(context, CheckAction::HandleExclusion, index, 0u64, access).ok == 0) {
                return CheckNeed::Failed;
            }
            if (host.apply(context, CheckAction::HandleAvailable, index, 0u64, access).ok == 0) { return CheckNeed::Failed; }
        }
        cursor.index += 1u64;
    }
    return host.apply(context, CheckAction::Aliases, 0u64, 0u64, CallAccess::Value).ok != 0 ? CheckNeed::Done : CheckNeed::Failed;
}
Optional<Text> source_argument_name(SignatureNode source,bool projection) on cpu {
 u64 offset=source.offset;
 while(true){
  ExprNode expression=unsafe_position<ExprNode>(unsafe_address(address_bits(source.storage.nodes)+offset));
  match(expression.kind){
   ExprKind::Name(name){return Optional<Text>(1,name);}
   ExprKind::Member(value){if(!projection){break;}offset=value.base.offset;}
   ExprKind::Index(value){if(!projection){break;}offset=value.base.offset;}
   ExprKind::Number(unused){break;} ExprKind::StaticU32(unused){break;} ExprKind::Bool(unused){break;} ExprKind::Call(unused){break;} ExprKind::Invoke(unused){break;} ExprKind::Construct(unused){break;} ExprKind::Specialize(unused){break;} ExprKind::FunctionRef(unused){break;} ExprKind::Cooperate(unused){break;} ExprKind::Target(unused){break;} ExprKind::Unary(unused){break;} ExprKind::Binary(unused){break;} ExprKind::Select(unused){break;}
  }
 }
 return Optional<Text>(0,Text(0,bootstrap.ast_storage::Span(0u64,0u64)));
}
Optional<Text> impl_read_input_root(SignatureNode source) on cpu {
    return source_argument_name(source,true);
}
ReadInputStep impl_read_input_step(Phase cursor,ReadInputFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){c.phase=1;return ReadInputStep(c,ReadInputNeed::Reference);}
 if(c.phase==1){if(facts.present!=0){return ReadInputStep(c,ReadInputNeed::BorrowedData);}c.phase=2;return ReadInputStep(c,ReadInputNeed::Root);}
 if(c.phase==2){if(facts.bound!=0){c.phase=5;return ReadInputStep(c,ReadInputNeed::Type);}c.phase=3;return ReadInputStep(c,ReadInputNeed::IsPlace);}
 if(c.phase==3){if(facts.place!=0){c.phase=4;return ReadInputStep(c,ReadInputNeed::Temporary);}c.phase=9;return ReadInputStep(c,ReadInputNeed::Aggregate);}
 if(c.phase==4){if(facts.temporary!=0){c.phase=9;return ReadInputStep(c,ReadInputNeed::Aggregate);}c.phase=5;return ReadInputStep(c,ReadInputNeed::Type);}
 if(c.phase==5){if(facts.owns!=0){c.phase=9;return ReadInputStep(c,ReadInputNeed::Aggregate);}c.phase=8;return ReadInputStep(c,ReadInputNeed::Place);}
 if(c.phase==8){if(facts.present==0){return ReadInputStep(c,ReadInputNeed::Empty);}c.phase=10;return ReadInputStep(c,ReadInputNeed::Storage);}
 if(c.phase==10){if(facts.storage==1){c.phase=12;return ReadInputStep(c,ReadInputNeed::Initialize);}if(facts.storage==2){c.phase=11;return ReadInputStep(c,ReadInputNeed::Writable);}return ReadInputStep(c,ReadInputNeed::Borrow);}
 if(c.phase==11){if(facts.writable!=0){c.phase=12;return ReadInputStep(c,ReadInputNeed::Initialize);}return ReadInputStep(c,ReadInputNeed::Borrow);}
 if(c.phase==12){return ReadInputStep(c,ReadInputNeed::Borrow);}
 if(c.phase==9){if(facts.present==0){return ReadInputStep(c,ReadInputNeed::Empty);}if(facts.owner!=0){return ReadInputStep(c,ReadInputNeed::Scoped);}if(facts.kind==3){c.phase=14;return ReadInputStep(c,ReadInputNeed::Application);}return ReadInputStep(c,ReadInputNeed::Resource);}
 return ReadInputStep(c,facts.application!=0 ? ReadInputNeed::OwnedReference : ReadInputNeed::Resource);
}
extern "C" MutableInputStep impl_mutable_input_step(Phase cursor,MutableInputFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){c.phase=1;return MutableInputStep(c,MutableInputNeed::Reference);}
 if(c.phase==1){if(facts.present!=0){return MutableInputStep(c,MutableInputNeed::Borrowed);}c.phase=2;return MutableInputStep(c,MutableInputNeed::IsPlace);}
 if(c.phase==2){if(facts.place!=0){c.phase=3;return MutableInputStep(c,MutableInputNeed::Place);}c.phase=5;return MutableInputStep(c,MutableInputNeed::Evaluate);}
 if(c.phase==3){if(facts.present==0){return MutableInputStep(c,MutableInputNeed::Empty);}c.phase=4;return MutableInputStep(c,MutableInputNeed::Dataset);}
 if(c.phase==4){if(facts.dataset!=0){return MutableInputStep(c,MutableInputNeed::Application);}c.phase=6;return MutableInputStep(c,MutableInputNeed::Owns);}
 if(c.phase==6){return MutableInputStep(c,facts.owns!=0 ? MutableInputNeed::Owned : MutableInputNeed::Plain);}
 return MutableInputStep(c,facts.continuing!=0 ? MutableInputNeed::Returned : MutableInputNeed::Empty);
}
extern "C" MutableValueStep impl_mutable_value_step(Phase cursor,u32 kind) on cpu {
 Phase c=cursor;
 if(c.phase==0){if(kind==2){c.phase=1;return MutableValueStep(c,MutableValueNeed::HoldData);}if(kind==3){c.phase=3;return MutableValueStep(c,MutableValueNeed::BindOwner);}return MutableValueStep(c,MutableValueNeed::Invalid);}
 if(c.phase==1){c.phase=2;return MutableValueStep(c,MutableValueNeed::BorrowData);}
 if(c.phase==2){return MutableValueStep(c,MutableValueNeed::Scoped);}
 if(c.phase==3){c.phase=4;return MutableValueStep(c,MutableValueNeed::OwnerPlace);}
 if(c.phase==4){c.phase=5;return MutableValueStep(c,MutableValueNeed::HoldOwner);}
 return MutableValueStep(c,MutableValueNeed::Reference);
}
extern "C" OwnedInputStep impl_owned_input_step(Phase cursor,OwnedInputFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){c.phase=1;return OwnedInputStep(c,facts.application!=0 ? OwnedInputNeed::Application : OwnedInputNeed::Model,reads(facts.access) ? 1 : 0);}
 if(c.phase==1){if(facts.borrowed!=0){return OwnedInputStep(c,OwnedInputNeed::Borrowed,0);}c.phase=2;return OwnedInputStep(c,OwnedInputNeed::Prepare,0);}
 if(c.phase==2){if(facts.access==CallAccess::InOut){c.phase=3;return OwnedInputStep(c,OwnedInputNeed::Available,0);}return OwnedInputStep(c,OwnedInputNeed::Reference,0);}
 if(c.phase==3){if(facts.available==0){return OwnedInputStep(c,OwnedInputNeed::Unavailable,0);}c.phase=4;return OwnedInputStep(c,OwnedInputNeed::Load,0);}
 return OwnedInputStep(c,OwnedInputNeed::Reference,0);
}
CallReferencePlan impl_plan_call_reference(ReferenceKind kind,ReferenceKind base,u32 atomic,CallAccess access) on cpu {
    if(atomic!=0&&access!=CallAccess::Atomic) {
        return CallReferencePlan(CallReferenceForm::BadAtomic,0,0);
    }
    CallReferenceForm form=CallReferenceForm::BadStorage;
    bool indexed=kind==ReferenceKind::Indexed;
    ReferenceKind source=indexed ? base : kind;
    if(source==ReferenceKind::Reference) { form=indexed ? CallReferenceForm::IndexedReference : CallReferenceForm::Reference; }
    if(source==ReferenceKind::Local) { form=indexed ? CallReferenceForm::IndexedLocal : CallReferenceForm::Local; }
    if(source==ReferenceKind::Element) { form=indexed ? CallReferenceForm::IndexedElement : CallReferenceForm::Element; }
    if(source==ReferenceKind::Application) { form=indexed ? CallReferenceForm::IndexedApplication : CallReferenceForm::Application; }
    if(source==ReferenceKind::View) { form=indexed ? CallReferenceForm::IndexedView : CallReferenceForm::View; }
    return CallReferencePlan(form,reads(access) ? 1 : 0,writes(access) ? 1 : 0);
}
CCallRequest c_request(CCallNeed need) on cpu {
    return CCallRequest(need,0u64,CallAccess::Value,0);
}
CCallArgument c_argument(u32 raw) on cpu {
    if (raw == 1) { return CCallArgument::Value; }
    if (raw == 2) { return CCallArgument::Reference; }
    if (raw == 3) { return CCallArgument::Scoped; }
    if (raw == 4) { return CCallArgument::Atomic; }
    return CCallArgument::Other;
}
CCallRequest impl_invoke_c_call(inout CCallCursor cursor,CCallInput input,u32 declared,CCallHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.action)
    requires nonzero(host.code.reg) requires nonzero(host.code.emit)
    requires nonzero(host.take_call) requires nonzero(host.returned) {
    address context = host.code.context;
    if(cursor.phase==0) {
        if(input.cpu==0) { return c_request(CCallNeed::BadTarget); }
        host.action(context,CCallAction::Begin,0u64,0);
        cursor.phase=1;
    }
    if(cursor.phase==2) {
        u32 retained=writes(cursor.access)&&cursor.access!=CallAccess::Atomic ? 1 : 0;
        host.action(context,CCallAction::AppendReference,cursor.next,retained);
        cursor.next+=1u64;
        cursor.phase=1;
    }
    if(cursor.phase==1) {
        while(cursor.next<input.count) {
            let parameter=host.inspect(context,cursor.next);
            CCallArgument kind=parameter.kind;
            if(kind==CCallArgument::Scoped) { kind=c_argument(host.action(context,CCallAction::Hold,0u64,0)); }
            if(parameter.reference!=0&&parameter.access==CallAccess::Read&&kind==CCallArgument::Value) {
                host.action(context,CCallAction::Materialize,0u64,0);
                kind=CCallArgument::Reference;
            }
            if(parameter.reference==0&&kind==CCallArgument::Value) {
                if(host.action(context,CCallAction::AppendValue,cursor.next,0)==0) { return c_request(CCallNeed::Failed); }
                cursor.next+=1u64;
                continue;
            }
            bool atomic=parameter.access==CallAccess::Atomic;
            if(parameter.reference==0||!((atomic&&kind==CCallArgument::Atomic)||(!atomic&&kind==CCallArgument::Reference))) {
                return c_request(CCallNeed::Invalid);
            }
            cursor.phase=2;
            cursor.access=parameter.access;
            return CCallRequest(CCallNeed::Reference,cursor.next,parameter.access,reads(parameter.access) ? 1 : 0);
        }
        cursor.phase=3;
        if(input.contract!=0) { return c_request(CCallNeed::Prove); }
    }
    if(cursor.phase==3) {
        usize at = 0u64;
        while (at < host.result_scalars.count) {
            u8 scalar = unsafe_position<u8>(unsafe_address(address_bits(host.result_scalars.data) + at * host.result_scalars.stride));
            usize register = host.code.reg(context, scalar);
            unsafe_position<usize>(unsafe_address(address_bits(host.result_regs) + at * size_of<usize>())) = register;
            at += 1u64;
        }
        cursor.phase=4;
        return c_request(CCallNeed::Memory);
    }
    if(cursor.phase==4) {
        write_call(host.code.output, host.payload_offset, context, host.take_call);
        host.code.emit(context, host.code.output);
        if(input.never_returns!=0) { return c_request(CCallNeed::Stop); }
        let counts=host.returned(context);
        cursor.written=counts.written;
        cursor.held=counts.held;
        cursor.phase=5;
    }
    if(cursor.phase==6) {
        if(declared!=0&&host.action(context,CCallAction::Forget,0u64,0)==0) { return c_request(CCallNeed::Failed); }
        cursor.phase=7;
        return c_request(CCallNeed::Assign);
    }
    if(cursor.phase==7) {
        host.action(context,CCallAction::Initialize,0u64,0);
        cursor.written-=1u64;
        cursor.phase=5;
    }
    if(cursor.written!=0u64) {
        host.action(context,CCallAction::TakeOutput,0u64,0);
        if(input.contract!=0) {
            cursor.phase=6;
            return c_request(CCallNeed::Guards);
        }
        host.action(context,CCallAction::AllGuards,0u64,0);
        cursor.phase=7;
        return c_request(CCallNeed::Assign);
    }
    if(cursor.held!=0u64) {
        cursor.held-=1u64;
        return c_request(CCallNeed::Finish);
    }
    return c_request(CCallNeed::Complete);
}
NativeReferenceForm impl_plan_native_reference(u32 layout,u32 components) on cpu {
    if(layout==0) { return NativeReferenceForm::Empty; }
    if(layout==1) { return NativeReferenceForm::Whole; }
    return components!=0 ? NativeReferenceForm::Parts : NativeReferenceForm::Words;
}
ContiguousForm impl_plan_contiguous(u32 symbolic,u64 components) on cpu {
    if(symbolic==0) { return ContiguousForm::Physical; }
    return components==1u64 ? ContiguousForm::True : ContiguousForm::Assumed;
}
u32 physical_word_at(PhysicalWords source, usize index) on cpu {
    if (source.local != 0) {
        usize slot = unsafe_position<usize>(unsafe_address(address_bits(source.slots.data) + index * source.slots.stride));
        return unsafe_position<u32>(unsafe_address(address_bits(source.words.data) + (slot - source.storage_start) * source.words.stride));
    }
    return source.first + unsafe_position<u32>(unsafe_address(address_bits(source.words.data) + index * source.words.stride));
}
u32 impl_physical_contiguous(PhysicalWords source,codec.ir_dataflow::Span offsets,u32 alignment) on cpu
 requires nonzero(alignment) {
 usize available = source.local != 0 ? source.slots.count : source.words.count;
 usize count = min(available, offsets.count);
 if(count==0u64){return 1;}
 u32 first = physical_word_at(source, 0u64);
 if(first%alignment!=0){return 0;}
 usize i=0u64;
 while(i<count){
  u32 word = physical_word_at(source, i);
  u32 offset = unsafe_position<u32>(unsafe_address(address_bits(offsets.data) + i * offsets.stride));
  if(word<first||word-first!=offset){return 0;}
  i+=1u64;
 }
 return 1;
}
FunctionValueStep impl_function_value_step(Phase cursor,FunctionValueFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){if(facts.cpu==0){return FunctionValueStep(c,FunctionValueNeed::BadTarget);}c.phase=1;return FunctionValueStep(c,FunctionValueNeed::Lower);}
 if(c.phase==1){if(facts.present==0){return FunctionValueStep(c,FunctionValueNeed::Empty);}c.phase=2;return FunctionValueStep(c,FunctionValueNeed::Kind);}
 if(c.phase==2){if(facts.signature==0){return FunctionValueStep(c,FunctionValueNeed::BadKind);}c.phase=3;return FunctionValueStep(c,FunctionValueNeed::Nonzero);}
 if(c.phase==3){if(facts.nonzero==0){return FunctionValueStep(c,FunctionValueNeed::Zero);}c.phase=4;return FunctionValueStep(c,FunctionValueNeed::Signature);}
 if(c.phase==4){c.phase=5;return FunctionValueStep(c,FunctionValueNeed::Arguments);}
 if(c.phase==5){if(facts.present==0){return FunctionValueStep(c,FunctionValueNeed::Empty);}c.phase=6;return FunctionValueStep(c,FunctionValueNeed::Contracts);}
 return FunctionValueStep(c,facts.contracts!=0 ? FunctionValueNeed::ReadyContract : FunctionValueNeed::ReadyPlain);
}
TakeAddressStep impl_take_address_step(Phase cursor,TakeAddressFacts facts) on cpu {
 Phase c=cursor;CallAccess access=CallAccess::Read;
 if(c.phase==0){if(facts.cpu==0){return TakeAddressStep(c,TakeAddressNeed::BadTarget,access);}if(facts.arguments!=1u64){return TakeAddressStep(c,TakeAddressNeed::BadCount,access);}c.phase=3;return TakeAddressStep(c,TakeAddressNeed::Place,access);}
 if(c.phase==3){if(facts.present==0){return TakeAddressStep(c,TakeAddressNeed::Empty,access);}c.phase=4;return TakeAddressStep(c,TakeAddressNeed::Layout,access);}
 if(c.phase==4){if(facts.owns!=0||facts.views!=0||facts.empty!=0){return TakeAddressStep(c,TakeAddressNeed::BadLayout,access);}c.phase=5;return TakeAddressStep(c,TakeAddressNeed::Origin,access);}
 if(c.phase==5){c.phase=6;return TakeAddressStep(c,TakeAddressNeed::Reference,facts.writable!=0?CallAccess::InOut:CallAccess::Read);}
 if(c.phase==6){c.phase=7;return TakeAddressStep(c,TakeAddressNeed::Register,access);}
 if(c.phase==7){c.phase=8;return TakeAddressStep(c,TakeAddressNeed::Storage,access);}
 if(c.phase==8){if(facts.storage==1){c.phase=9;return TakeAddressStep(c,TakeAddressNeed::LocalOrigin,access);}if(facts.storage==2){c.phase=11;return TakeAddressStep(c,TakeAddressNeed::ReferenceIdentity,access);}c.phase=10;return TakeAddressStep(c,TakeAddressNeed::CopyOrigin,access);}
 if(c.phase==9){c.phase=10;return TakeAddressStep(c,TakeAddressNeed::Tail,access);}
 if(c.phase==10){c.phase=11;return TakeAddressStep(c,TakeAddressNeed::StorageIdentity,access);}
 if(c.phase==11){c.phase=12;return TakeAddressStep(c,TakeAddressNeed::Emit,access);}
 return TakeAddressStep(c,TakeAddressNeed::Complete,access);
}
void emit_dataset_window(address context, usize field, DatasetWriteRegion region, NativeEmitter code,
    cfn<void,address,usize,usize> emit) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(emit) {
    usize start=field;
    if (region.word!=0) {
        usize word=emit_constant(code,NATIVE_U64,u64(region.word));
        start=code.reg(code.context,NATIVE_U64);
        write_binary(code.output,start,NATIVE_ADD,u8(0),field,word);
        code.emit(code.context,code.output);
    }
    usize bytes=emit_constant(code,NATIVE_U32,u64(region.bytes));
    emit(context,start,bytes);
}
void lower_dataset_windows(address context, DatasetWriteSlice slice, NativeEmitter code,
    cfn<void,address,usize,usize> emit) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(emit) {
    usize field=code.reg(code.context,NATIVE_U64);
    write_cast(code.output,field,slice.source);
    code.emit(code.context,code.output);
    DatasetWriteRegion current=unsafe_position<DatasetWriteRegion>(slice.regions);
    usize index=1u64;
    while (index<slice.count) {
        DatasetWriteRegion part=unsafe_position<DatasetWriteRegion>(
            unsafe_address(address_bits(slice.regions)+index*size_of<DatasetWriteRegion>()));
        u64 end=u64(current.word)+u64(current.bytes);
        u64 part_end=u64(part.word)+u64(part.bytes);
        if (u64(part.word)<=end && part_end-u64(current.word)<=4294967295u64) {
            if (part_end>end) { current.bytes=u32(part_end-u64(current.word)); }
        } else {
            emit_dataset_window(context,field,current,code,emit);
            current=part;
        }
        index+=1u64;
    }
    emit_dataset_window(context,field,current,code,emit);
}
void impl_lower_call_dataset_writes(address context, usize arguments, NativeEmitter code,
    cfn<DatasetWriteSlice,address,usize> select, cfn<void,address,usize,usize> emit) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(select) requires nonzero(emit) {
    usize argument=0u64;
    while (argument<arguments) {
        DatasetWriteSlice slice=select(context,argument);
        if (slice.count!=0u64) { lower_dataset_windows(context,slice,code,emit); }
        argument+=1u64;
    }
}
