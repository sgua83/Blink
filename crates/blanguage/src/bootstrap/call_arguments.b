module bootstrap.call_arguments;
import bootstrap.ordered_tree;
import bootstrap.proof_origins;
import bootstrap.clause_storage;
import bootstrap.output_bindings;
import codec.type_layout;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;
import bootstrap.names;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

extern "C" void RtlMoveMemory(address output, address input, u64 bytes) on cpu from "KERNEL32.dll";
bool reads(CallAccess access) on cpu {return access==CallAccess::Read||access==CallAccess::InOut||access==CallAccess::Atomic;}
bool writes(CallAccess access) on cpu {return access==CallAccess::Write||access==CallAccess::InOut||access==CallAccess::Atomic;}
bool retained_consumer(CallAccess access,ArgumentKind kind,u32 scoped_dataset) on cpu {
 if(access==CallAccess::Value){return kind==ArgumentKind::Data||kind==ArgumentKind::OwnedValue;}
 return writes(access)&&(kind==ArgumentKind::OwnedReference||kind==ArgumentKind::BorrowedData
  ||kind==ArgumentKind::Data||scoped_dataset!=0);
}
extern "C" SourceNeed lower_source(inout SourcePhase phase, Parameter parameter, SourceFacts facts, address context,
    cfn<u32,address,SourceAction> apply) on cpu
    requires nonzero(apply) {
    if (phase == SourcePhase::Dataset) {
        if (facts.continuing != 0) {
            apply(context, facts.present != 0 ? SourceAction::ReturnDataset : SourceAction::MissingDataset);
        }
        return SourceNeed::Done;
    }
    if (phase == SourcePhase::Reference) {
        if (facts.present != 0 || apply(context, SourceAction::DatasetReference) != 0) {
            return SourceNeed::Done;
        }
        return SourceNeed::Scoped;
    }
    if (phase == SourcePhase::Read || phase == SourcePhase::Value) {
        if (facts.continuing != 0) {
            if (facts.present == 0) { apply(context, SourceAction::MissingValue); }
            else { apply(context, phase == SourcePhase::Value ? SourceAction::ReturnValue : SourceAction::ReturnRead); }
        }
        return SourceNeed::Done;
    }

    if (parameter.form == ParameterForm::Acceleration) {
        apply(context, SourceAction::Acceleration);
        return SourceNeed::Done;
    }
    if (parameter.form == ParameterForm::Texture) { return SourceNeed::Texture; }
    if (parameter.form == ParameterForm::Dataset) {
        if (parameter.access == CallAccess::Value) {
            phase = SourcePhase::Dataset;
            return SourceNeed::Dataset;
        }
        phase = SourcePhase::Reference;
        return SourceNeed::ApplicationReference;
    }
    if (parameter.form == ParameterForm::Tile) {
        apply(context, SourceAction::Tile);
        return SourceNeed::Done;
    }
    if (parameter.access == CallAccess::Atomic) { return SourceNeed::Atomic; }
    if (writes(parameter.access)) { return SourceNeed::Mutable; }
    if (parameter.access == CallAccess::Read) {
        phase = SourcePhase::Read;
        return SourceNeed::Read;
    }
    phase = SourcePhase::Value;
    return SourceNeed::Value;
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

extern "C" BuildNeed build_arguments(inout BuildCursor cursor, u64 count, u64 parameters, u32 lowered,
    address context, BuildHost host) on cpu
    requires nonzero(host.before) requires nonzero(host.append) requires nonzero(host.declares_output)
    requires nonzero(host.apply) requires nonzero(host.held_count) requires nonzero(host.held) {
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
        if (formal.form == ParameterForm::Dataset && argument.kind == ArgumentKind::BorrowedData) {
            if (formal.access == CallAccess::Write ||
                (formal.access == CallAccess::InOut && host.declares_output(context, cursor.index) != 0)) {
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
        cursor.parameter = host.before(context, cursor.index);
        cursor.phase = BuildPhase::Lowered;
        return BuildNeed::Lower;
    }

    u64 length = host.held_count(context);
    u64 slot = 0u64;
    while (slot < length) {
        ArgumentFacts argument = host.held(context, slot);
        if (!scoped_argument(argument)) {
            BuildAction action = argument.kind == ArgumentKind::OwnedReference ?
                BuildAction::Discard : BuildAction::Restore;
            host.apply(context, action, slot);
        }
        slot += 1u64;
    }
    host.apply(context, BuildAction::After, 0u64);
    return cursor.retains != 0 ? BuildNeed::Retained : BuildNeed::Ready;
}

extern "C" u32 retain_arguments(inout u32 collected, u64 count, address context, RetainHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.access) requires nonzero(host.apply) requires nonzero(host.next) {
    if (collected == 0) {
        u64 index = 0u64;
        while (index < count) {
            ArgumentFacts argument = host.inspect(context, index);
            if (scoped_argument(argument)) { host.apply(context, RetainAction::Scoped, index); }
            if (writes(host.access(context, index))) {
                if (argument.kind == ArgumentKind::OwnedReference) { host.apply(context, RetainAction::TransferOwned, index); }
                else if (argument.kind == ArgumentKind::BorrowedData) { host.apply(context, RetainAction::TransferData, index); }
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
        if (host.inspect(context, index).kind == ArgumentKind::Reference) { host.apply(context, RetainAction::Reference, index); }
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

extern "C" CheckNeed check_arguments(inout CheckCursor cursor, u64 count, address context, CheckHost host) on cpu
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

extern "C" Optional<Text> read_input_root(SignatureNode source) on cpu {
 u64 offset=source.offset;
 while(true){
  ExprNode expression=unsafe_position<ExprNode>(unsafe_address(address_bits(source.storage.nodes)+offset));
  match(expression.kind){
   ExprKind::Name(name){return Optional<Text>(1,name);}
   ExprKind::Member(value){offset=value.base.offset;}
   ExprKind::Index(value){offset=value.base.offset;}
   ExprKind::Number(unused){break;} ExprKind::StaticU32(unused){break;} ExprKind::Bool(unused){break;} ExprKind::Call(unused){break;} ExprKind::Invoke(unused){break;} ExprKind::Construct(unused){break;} ExprKind::Specialize(unused){break;} ExprKind::FunctionRef(unused){break;} ExprKind::Cooperate(unused){break;} ExprKind::Target(unused){break;} ExprKind::Unary(unused){break;} ExprKind::Binary(unused){break;} ExprKind::Select(unused){break;}
  }
 }
 return Optional<Text>(0,Text(0,bootstrap.ast_storage::Span(0u64,0u64)));
}
extern "C" ReadInputStep read_input_step(Phase cursor,ReadInputFacts facts) on cpu {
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

extern "C" MutableInputStep mutable_input_step(Phase cursor,MutableInputFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){c.phase=1;return MutableInputStep(c,MutableInputNeed::Reference);}
 if(c.phase==1){if(facts.present!=0){return MutableInputStep(c,MutableInputNeed::Borrowed);}c.phase=2;return MutableInputStep(c,MutableInputNeed::IsPlace);}
 if(c.phase==2){if(facts.place!=0){c.phase=3;return MutableInputStep(c,MutableInputNeed::Place);}c.phase=5;return MutableInputStep(c,MutableInputNeed::Evaluate);}
 if(c.phase==3){if(facts.present==0){return MutableInputStep(c,MutableInputNeed::Empty);}c.phase=4;return MutableInputStep(c,MutableInputNeed::Dataset);}
 if(c.phase==4){if(facts.dataset!=0){return MutableInputStep(c,MutableInputNeed::Application);}c.phase=6;return MutableInputStep(c,MutableInputNeed::Owns);}
 if(c.phase==6){return MutableInputStep(c,facts.owns!=0 ? MutableInputNeed::Owned : MutableInputNeed::Plain);}
 return MutableInputStep(c,facts.continuing!=0 ? MutableInputNeed::Returned : MutableInputNeed::Empty);
}
extern "C" MutableValueStep mutable_value_step(Phase cursor,u32 kind) on cpu {
 Phase c=cursor;
 if(c.phase==0){if(kind==2){c.phase=1;return MutableValueStep(c,MutableValueNeed::HoldData);}if(kind==3){c.phase=3;return MutableValueStep(c,MutableValueNeed::BindOwner);}return MutableValueStep(c,MutableValueNeed::Invalid);}
 if(c.phase==1){c.phase=2;return MutableValueStep(c,MutableValueNeed::BorrowData);}
 if(c.phase==2){return MutableValueStep(c,MutableValueNeed::Scoped);}
 if(c.phase==3){c.phase=4;return MutableValueStep(c,MutableValueNeed::OwnerPlace);}
 if(c.phase==4){c.phase=5;return MutableValueStep(c,MutableValueNeed::HoldOwner);}
 return MutableValueStep(c,MutableValueNeed::Reference);
}
extern "C" OwnedInputStep owned_input_step(Phase cursor,OwnedInputFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){c.phase=1;return OwnedInputStep(c,facts.application!=0 ? OwnedInputNeed::Application : OwnedInputNeed::Model,reads(facts.access) ? 1 : 0);}
 if(c.phase==1){if(facts.borrowed!=0){return OwnedInputStep(c,OwnedInputNeed::Borrowed,0);}c.phase=2;return OwnedInputStep(c,OwnedInputNeed::Prepare,0);}
 if(c.phase==2){if(facts.access==CallAccess::InOut){c.phase=3;return OwnedInputStep(c,OwnedInputNeed::Available,0);}return OwnedInputStep(c,OwnedInputNeed::Reference,0);}
 if(c.phase==3){if(facts.available==0){return OwnedInputStep(c,OwnedInputNeed::Unavailable,0);}c.phase=4;return OwnedInputStep(c,OwnedInputNeed::Load,0);}
 return OwnedInputStep(c,OwnedInputNeed::Reference,0);
}

extern "C" CallReferencePlan plan_call_reference(ReferenceKind kind,ReferenceKind base,u32 atomic,CallAccess access) on cpu {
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

extern "C" CCallRequest invoke_c_call(inout CCallCursor cursor,CCallInput input,u32 declared,address context,CCallHost host) on cpu
    requires nonzero(host.begin) requires nonzero(host.inspect) requires nonzero(host.hold)
    requires nonzero(host.materialize) requires nonzero(host.append_value) requires nonzero(host.append_reference)
    requires nonzero(host.registers) requires nonzero(host.emit) requires nonzero(host.returned)
    requires nonzero(host.take_output) requires nonzero(host.all_guards) requires nonzero(host.forget)
    requires nonzero(host.initialize) {
    if(cursor.phase==0) {
        if(input.cpu==0) { return c_request(CCallNeed::BadTarget); }
        host.begin(context);
        cursor.phase=1;
    }
    if(cursor.phase==2) {
        u32 retained=writes(cursor.access)&&cursor.access!=CallAccess::Atomic ? 1 : 0;
        host.append_reference(context,cursor.next,retained);
        cursor.next+=1u64;
        cursor.phase=1;
    }
    if(cursor.phase==1) {
        while(cursor.next<input.count) {
            let parameter=host.inspect(context,cursor.next);
            CCallArgument kind=parameter.kind;
            if(kind==CCallArgument::Scoped) { kind=host.hold(context); }
            if(parameter.reference!=0&&parameter.access==CallAccess::Read&&kind==CCallArgument::Value) {
                host.materialize(context);
                kind=CCallArgument::Reference;
            }
            if(parameter.reference==0&&kind==CCallArgument::Value) {
                if(host.append_value(context,cursor.next)==0) { return c_request(CCallNeed::Failed); }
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
        host.registers(context);
        cursor.phase=4;
        return c_request(CCallNeed::Memory);
    }
    if(cursor.phase==4) {
        host.emit(context);
        if(input.never_returns!=0) { return c_request(CCallNeed::Stop); }
        let counts=host.returned(context);
        cursor.written=counts.written;
        cursor.held=counts.held;
        cursor.phase=5;
    }
    if(cursor.phase==6) {
        if(declared!=0&&host.forget(context)==0) { return c_request(CCallNeed::Failed); }
        cursor.phase=7;
        return c_request(CCallNeed::Assign);
    }
    if(cursor.phase==7) {
        host.initialize(context);
        cursor.written-=1u64;
        cursor.phase=5;
    }
    if(cursor.written!=0u64) {
        host.take_output(context);
        if(input.contract!=0) {
            cursor.phase=6;
            return c_request(CCallNeed::Guards);
        }
        host.all_guards(context);
        cursor.phase=7;
        return c_request(CCallNeed::Assign);
    }
    if(cursor.held!=0u64) {
        cursor.held-=1u64;
        return c_request(CCallNeed::Finish);
    }
    return c_request(CCallNeed::Complete);
}

extern "C" NativeReferenceForm plan_native_reference(u32 layout,u32 components) on cpu {
    if(layout==0) { return NativeReferenceForm::Empty; }
    if(layout==1) { return NativeReferenceForm::Whole; }
    return components!=0 ? NativeReferenceForm::Parts : NativeReferenceForm::Words;
}
extern "C" ContiguousForm plan_contiguous(u32 symbolic,u64 components) on cpu {
    if(symbolic==0) { return ContiguousForm::Physical; }
    return components==1u64 ? ContiguousForm::True : ContiguousForm::Assumed;
}

extern "C" u32 physical_contiguous(u32 first,u32 alignment,u64 count,address context,cfn<ReferenceOffset,address> next) on cpu
 requires nonzero(alignment) requires nonzero(next) {
 if(first%alignment!=0){return 0;}
 u64 i=0u64;while(i<count){ReferenceOffset part=next(context);if(part.word<first||part.word-first!=part.offset){return 0;}i+=1u64;}
 return 1;
}

extern "C" FunctionValueStep function_value_step(Phase cursor,FunctionValueFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){if(facts.cpu==0){return FunctionValueStep(c,FunctionValueNeed::BadTarget);}c.phase=1;return FunctionValueStep(c,FunctionValueNeed::Lower);}
 if(c.phase==1){if(facts.present==0){return FunctionValueStep(c,FunctionValueNeed::Empty);}c.phase=2;return FunctionValueStep(c,FunctionValueNeed::Kind);}
 if(c.phase==2){if(facts.signature==0){return FunctionValueStep(c,FunctionValueNeed::BadKind);}c.phase=3;return FunctionValueStep(c,FunctionValueNeed::Nonzero);}
 if(c.phase==3){if(facts.nonzero==0){return FunctionValueStep(c,FunctionValueNeed::Zero);}c.phase=4;return FunctionValueStep(c,FunctionValueNeed::Signature);}
 if(c.phase==4){c.phase=5;return FunctionValueStep(c,FunctionValueNeed::Arguments);}
 if(c.phase==5){if(facts.present==0){return FunctionValueStep(c,FunctionValueNeed::Empty);}c.phase=6;return FunctionValueStep(c,FunctionValueNeed::Contracts);}
 return FunctionValueStep(c,facts.contracts!=0 ? FunctionValueNeed::ReadyContract : FunctionValueNeed::ReadyPlain);
}

extern "C" TakeAddressStep take_address_step(Phase cursor,TakeAddressFacts facts) on cpu {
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
extern "C" u32 walk_address_sources(u32 unavailable, AddressSourceWalk walk, AddressSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.projection) {
    if (unavailable != 0) { return 0; }
    while (true) {
        let entry = host.next(host.context);
        if (entry.kind == AddressSourceKind::End) { return 1; }
        if (entry.possible == 0) { continue; }
        if (entry.kind == AddressSourceKind::Position) {
            if (host.projection(host.context) == 0) { return 0; }
        } else if (walk != AddressSourceWalk::Write || entry.kind != AddressSourceKind::Inactive) {
            return 0;
        }
    }
}

extern "C" void normalize_address_origin(u32 derived, u32 pending, OriginNormalizationHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) {
    if (derived == 0) {
        host.emit(host.context, OriginSourceAction::Direct);
        return;
    }
    while (true) {
        let source = host.next(host.context);
        if (source.kind == OriginSourceKind::End) { break; }
        OriginSourceAction action = OriginSourceAction::Retain;
        if (source.kind == OriginSourceKind::Position && source.layout_matches != 0) {
            action = OriginSourceAction::Project;
        } else if (source.kind == OriginSourceKind::Inactive) {
            action = OriginSourceAction::Inactive;
        } else if (source.kind == OriginSourceKind::External) {
            action = OriginSourceAction::External;
        }
        host.emit(host.context, action);
    }
    if (pending != 0) { host.emit(host.context, OriginSourceAction::Pending); }
}

usize find_address_component(u32 word, usize parts, address context,
    cfn<u32,address,usize> ensures memory(read) offset) on cpu requires nonzero(offset) {
    usize index = 0u64;
    while (index < parts && offset(context, index) != word) { index += 1u64; }
    return index;
}

extern "C" OriginProjectionResult project_address_origin(usize selected, usize parent,
    u32 selected_writable, u32 parent_writable, OriginProjectionHost host) on cpu
    requires nonzero(host.selected) requires nonzero(host.parent_offset)
    requires nonzero(host.parent) requires nonzero(host.emit) {
    usize slot = 0u64;
    while (slot < selected) {
        let field = host.selected(host.context, slot);
        let index = find_address_component(field.word, parent, host.context, host.parent_offset);
        if (index == parent) { return OriginProjectionResult::Missing; }
        let candidate = host.parent(host.context, index);
        host.emit(host.context, index, candidate.word, candidate.initialized | field.initialized);
        slot += 1u64;
    }
    return selected_writable != 0 && parent_writable != 0
        ? OriginProjectionResult::Writable : OriginProjectionResult::ReadOnly;
}

extern "C" u32 address_position_at(u32 word, usize parts, u32 stored, AddressPositionRoot root,
    AddressPositionHost host) on cpu requires nonzero(host.offset) requires nonzero(host.initialized)
    requires nonzero(host.emit) requires nonzero(host.next) requires nonzero(host.resolve)
    requires nonzero(host.same) requires nonzero(host.accept) requires nonzero(host.pending) {
    let slot = find_address_component(word, parts, host.context, host.offset);
    if (slot == parts) { return 0; }
    if (stored != 0) {
        host.emit(host.context, slot, AddressPositionValue::Stored);
        return 1;
    }
    if (root != AddressPositionRoot::Dataset && host.initialized(host.context, slot) != 0) {
        host.emit(host.context, slot, AddressPositionValue::Initialized);
        return 1;
    }
    if (root == AddressPositionRoot::Other) { return 0; }

    u32 agreed = 0;
    while (true) {
        let source = host.next(host.context);
        if (source.kind == AddressSourceKind::End) { break; }
        if (source.possible == 0) { continue; }
        if (source.kind != AddressSourceKind::Position || host.resolve(host.context, slot) == 0) { return 0; }
        if (agreed != 0 && host.same(host.context) == 0) { return 0; }
        host.accept(host.context);
        agreed = 1;
    }
    if (root == AddressPositionRoot::Dataset && host.pending(host.context) != 0) { return 0; }
    return agreed;
}

extern "C" ContentWriteCoverage classify_content_write(ContentStorageKind storage, u32 has_position,
    ContentWriteHost host) on cpu requires nonzero(host.same_index) requires nonzero(host.same_word)
    requires nonzero(host.same_position) requires nonzero(host.may_write) {
    let indexed = storage == ContentStorageKind::Indexed;
    let same = indexed ? host.same_index(host.context) != 0 : storage == ContentStorageKind::Direct;
    if (same && host.same_word(host.context) != 0) { return ContentWriteCoverage::Complete; }
    if (has_position == 0) { return ContentWriteCoverage::Disjoint; }
    if (!indexed && host.same_position(host.context) != 0) { return ContentWriteCoverage::Complete; }
    return host.may_write(host.context) != 0 ? ContentWriteCoverage::Partial : ContentWriteCoverage::Disjoint;
}

extern "C" void borrowed_address_positions(usize fields, BorrowedPositionHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.remember) requires nonzero(host.compare)
    requires nonzero(host.forget) requires nonzero(host.publish) {
    usize remaining = fields;
    u32 retain = 0;
    while (remaining != 0u64) {
        let source = host.next(host.context);
        if (source.kind == AddressSourceKind::End) { break; }
        if (source.possible == 0) { continue; }
        if (source.kind != AddressSourceKind::Position) {
            retain = 0;
            break;
        }
        usize field = 0u64;
        while (field < fields) {
            if (retain == 0) {
                if (host.remember(host.context, field) == 0) { remaining -= 1u64; }
            } else if (host.compare(host.context, field) == BorrowedPositionMatch::Different) {
                host.forget(host.context, field);
                remaining -= 1u64;
            }
            field += 1u64;
        }
        retain = 1;
    }
    usize field = 0u64;
    while (field < fields) {
        host.publish(host.context, field, retain);
        field += 1u64;
    }
}

extern "C" u32 address_layout_valid(AddressLayoutHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.validate) {
    while (true) {
        let source = host.next(host.context);
        if (source.kind == AddressLayoutKind::End) { return 1; }
        if (source.kind == AddressLayoutKind::Trusted) { continue; }
        if (source.kind == AddressLayoutKind::Unknown) { return 0; }
        if (source.kind == AddressLayoutKind::Parent && source.fits == 0) { return 0; }
        if (host.validate(host.context) == 0) { return 0; }
    }
}

extern "C" u32 query_address_origin(AddressOriginRoot root, AddressOriginQuery query, AddressOriginHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.follow)
    requires nonzero(host.symbolic_relation) requires nonzero(host.possible) {
    if (query == AddressOriginQuery::Storage) {
        if (root == AddressOriginRoot::External) { return 0; }
        if (root != AddressOriginRoot::Derived) { return host.possible(host.context); }
    } else if (root != AddressOriginRoot::Derived && root != AddressOriginRoot::Dataset) {
        return 0;
    }
    while (true) {
        let source = host.next(host.context);
        if (source == AddressOriginSource::End) { return 0; }
        if (source == AddressOriginSource::Position) {
            if (host.follow(host.context) != 0) { return 1; }
        } else if (query == AddressOriginQuery::Symbolic) {
            if (source == AddressOriginSource::Symbolic) { return 1; }
            if (source == AddressOriginSource::Relation && host.symbolic_relation(host.context) != 0) { return 1; }
        }
    }
}

extern "C" void bind_address_origin(AddressOriginRoot root, AddressOriginBindingMode mode, AddressOriginBindingHost host) on cpu
    requires nonzero(host.parameter) requires nonzero(host.unresolved_parameter)
    requires nonzero(host.bind_borrow) requires nonzero(host.external)
    requires nonzero(host.clear_positions) requires nonzero(host.index) requires nonzero(host.unresolved_index) {
    if (root == AddressOriginRoot::Stored) { return; }
    if (root == AddressOriginRoot::Parameter) {
        if (mode == AddressOriginBindingMode::Outputs) { return; }
        if (host.parameter(host.context) != 0) {
            host.clear_positions(host.context);
        } else if (mode == AddressOriginBindingMode::Call) {
            host.unresolved_parameter(host.context);
            host.clear_positions(host.context);
        }
        return;
    }
    if (root == AddressOriginRoot::External) {
        host.external(host.context);
    } else if (root != AddressOriginRoot::Dataset || mode != AddressOriginBindingMode::Substitute) {
        host.bind_borrow(host.context);
    }
    if (mode == AddressOriginBindingMode::Call) { host.clear_positions(host.context); }
    if (root == AddressOriginRoot::Dataset || root == AddressOriginRoot::Resource) {
        if (host.index(host.context) == 0) { host.unresolved_index(host.context); }
    }
}

extern "C" address bind_address_identity_values(address original,address output,
    AddressOriginBindingMode mode, AddressIdentityHost host) on cpu
    requires nonzero(host.bound_address) requires nonzero(host.sources) {
    let count = unsafe_position<OrderedTree>(original).count;
    if (mode != AddressOriginBindingMode::Outputs) {
        usize slot = 0u64;
        while (slot < count) {
            let bound = host.bound_address(host.context, origin_list_entry(original, slot));
            if (bound != address()) { return bound; }
            slot += 1u64;
        }
    }
    usize slot = 0u64;
    while (slot < count) {
        let original_id = origin_list_entry(original, slot);
        let sources = host.sources(host.context, original_id);
        if (sources.count != 0u64) {
            let width = mode == AddressOriginBindingMode::Substitute ? sources.count : 1u64;
            origin_list_append(output, sources.records, width);
        } else if (mode == AddressOriginBindingMode::Outputs ||
                   (mode == AddressOriginBindingMode::Substitute && sources.present == 0)) {
            origin_list_append(output, original_id, 1u64);
        }
        slot += 1u64;
    }
    return address();
}

extern "C" void bind_external_address_storage(AddressStorageHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.local) requires nonzero(host.emit) {
    while (true) {
        let source = host.next(host.context);
        if (source == AddressSourceKind::End) { return; }
        let external = source == AddressSourceKind::Position && host.local(host.context) != 0;
        host.emit(host.context, external ? 1 : 0);
    }
}

extern "C" void join_address_identities(usize width, usize left, usize right, u32 conditional, AddressJoinHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.inspect) requires nonzero(host.emit) {
    if (width == 0u64 || (left == 0u64 && right == 0u64)) { return; }
    host.reserve(host.context, width);
    usize component = 0u64;
    while (component < width) {
        let entry = host.inspect(host.context, component);
        AddressJoinAction action = AddressJoinAction::Keep;
        if (entry.equal == 0) {
            if (entry.storage == 0) { action = AddressJoinAction::Unknown; }
            else if (conditional != 0) { action = AddressJoinAction::Conditional; }
            else { action = AddressJoinAction::Union; }
        }
        host.emit(host.context, component, action);
        component += 1u64;
    }
}

extern "C" void join_borrow_components(usize width, u32 conditional, BorrowJoinHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.branch_paths) requires nonzero(host.restrict_left)
    requires nonzero(host.merge_right) requires nonzero(host.union_right) {
    usize component = 0u64;
    if (conditional == 0) {
        while (component < width) {
            host.union_right(host.context, component);
            component += 1u64;
        }
        return;
    }
    bool prepared = false;
    while (component < width) {
        if (host.equal(host.context, component) == 0) {
            if (!prepared) {
                host.branch_paths(host.context);
                prepared = true;
            }
            host.restrict_left(host.context, component);
            host.merge_right(host.context, component);
        }
        component += 1u64;
    }
}

TaskBorrowAction task_borrow_action(TaskBorrowEdge edge, TaskBorrowProjection projection) on cpu {
    if (edge.kind == TaskBorrowSource::Task) {
        if (projection == TaskBorrowProjection::Returned) { return TaskBorrowAction::TakeReturned; }
        if (projection == TaskBorrowProjection::Initialized) { return TaskBorrowAction::TakeInitialized; }
    }
    if (edge.kind == TaskBorrowSource::Inactive && projection == TaskBorrowProjection::Initialized) {
        return TaskBorrowAction::Omit;
    }
    if (projection == TaskBorrowProjection::Writes || projection == TaskBorrowProjection::Places) {
        if (edge.kind == TaskBorrowSource::Task) { return TaskBorrowAction::ProjectCaptures; }
        if (edge.kind == TaskBorrowSource::Position) {
            return projection == TaskBorrowProjection::Places || edge.writable != 0
                ? TaskBorrowAction::Keep : TaskBorrowAction::Omit;
        }
        if (edge.kind == TaskBorrowSource::TaskOutput) {
            // Until completion is received, a memory effect covers all returned owners.
            if (edge.held == TaskBorrowProjection::ReturnedWithCompletion) { return TaskBorrowAction::ProjectReturnedOwners; }
            if (edge.held == TaskBorrowProjection::Writes) { return TaskBorrowAction::ProjectWrites; }
            if (edge.held == TaskBorrowProjection::Places) { return TaskBorrowAction::ProjectRequested; }
        }
        if (edge.kind == TaskBorrowSource::Inactive || edge.kind == TaskBorrowSource::Storage) {
            return TaskBorrowAction::Omit;
        }
    }
    if (edge.kind == TaskBorrowSource::Inactive || edge.kind == TaskBorrowSource::Unresolved) {
        return TaskBorrowAction::Keep;
    }
    return TaskBorrowAction::Defer;
}

extern "C" void project_task_borrows(usize count, TaskBorrowProjection projection, u32 pending, TaskBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.emit_pending) {
    usize source = 0u64;
    while (source < count) {
        TaskBorrowEdge edge = host.next(host.context);
        TaskBorrowAction action = task_borrow_action(edge, projection);
        if (action != TaskBorrowAction::Omit) { host.emit(host.context, edge, action); }
        source += 1u64;
    }
    if (pending != 0) { host.emit_pending(host.context); }
}

extern "C" void project_borrow_fields(BorrowFieldSpan fields, usize count, BorrowFieldKind kind, u32 pending, BorrowFieldHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.reserve) requires nonzero(host.emit) requires nonzero(host.emit_pending) {
    usize source = 0u64;
    while (source < count) {
        let projected = host.next(host.context);
        if (fields.count != 0u64) {
            let tail = host.reserve(host.context, fields.count);
            usize field = 0u64;
            while (field < fields.count) {
                let offset = field * size_of<usize>();
                let from = unsafe_address(address_bits(fields.data) + offset);
                let to = unsafe_address(address_bits(tail) + offset);
                unsafe_position<usize>(to) = unsafe_position<usize>(from);
                field += 1u64;
            }
        }
        BorrowFieldAction action = BorrowFieldAction::Field;
        if (kind == BorrowFieldKind::Element) {
            action = projected != 0 ? BorrowFieldAction::ExpandElement : BorrowFieldAction::Element;
        }
        host.emit(host.context, action, fields.count);
        source += 1u64;
    }
    if (pending != 0) { host.emit_pending(host.context); }
}

void visit_call_source_task(CallSourceShape source,address context,cfn<void,address,CallSourceTaskPart,usize> visit) on cpu
    requires nonzero(visit) {
    visit(context, CallSourceTaskPart::Captures, 0u64);
    visit(context, CallSourceTaskPart::Initialized, 0u64);
    usize output = 0u64;
    while (output < source.outputs) {
        visit(context, CallSourceTaskPart::Output, output);
        output += 1u64;
    }
    usize completion = 0u64;
    while (completion < source.completions) {
        visit(context, CallSourceTaskPart::Completion, completion);
        completion += 1u64;
    }
    usize guard = 0u64;
    while (guard < source.guards) {
        visit(context, CallSourceTaskPart::Guard, guard);
        guard += 1u64;
    }
}

extern "C" void bind_call_borrow_source(CallSourceShape source, CallSourceHost host) on cpu
    requires nonzero(host.lookup) requires nonzero(host.borrow) requires nonzero(host.identity)
    requires nonzero(host.index) requires nonzero(host.task) requires nonzero(host.finish) {
    if (source.kind == CallSourceKind::Data || source.kind == CallSourceKind::Parameter) {
        if (host.lookup(host.context) == 0) {
            host.finish(host.context, CallSourceKind::Missing);
            return;
        }
        if (source.kind == CallSourceKind::Parameter) {
            usize index = 0u64;
            while (index < source.indices) {
                host.index(host.context, index);
                index += 1u64;
            }
            host.borrow(host.context);
            host.finish(host.context, CallSourceKind::Parameter);
        } else if (host.borrow(host.context) == 0 && host.identity(host.context) == 0) {
            host.finish(host.context, CallSourceKind::Missing);
        }
        return;
    }
    if (source.kind == CallSourceKind::Task) {
        visit_call_source_task(source,host.context,host.task);
    }
    host.finish(host.context, source.kind);
}

void rename_output_source(address bindings,OutputSourceHost host,OutputSourcePart part,usize index) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) {
    let original = host.identity(host.context,part,index);
    if (original == address()) { return; }
    let replacement = find_output_binding(bindings,original);
    if (replacement != address()) { host.rename(host.context,part,index,replacement); }
}

extern "C" void bind_output_borrow_source(CallSourceShape source,address bindings,OutputSourceHost host) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) requires nonzero(host.child) requires nonzero(host.task) {
    if (source.kind == CallSourceKind::Keep) { return; }
    if (source.kind == CallSourceKind::Task) {
        visit_call_source_task(source,host.context,host.task);
        return;
    }
    if (source.kind == CallSourceKind::Data || source.kind == CallSourceKind::Parameter) {
        rename_output_source(bindings,host,OutputSourcePart::Root,0u64);
        usize index = 0u64;
        while (index < source.indices) {
            rename_output_source(bindings,host,OutputSourcePart::Index,index);
            index += 1u64;
        }
        return;
    }
    host.child(host.context,source.kind);
    if (source.kind == CallSourceKind::Element) {
        rename_output_source(bindings,host,OutputSourcePart::Index,0u64);
    } else if (source.kind == CallSourceKind::TaskOutput) {
        usize result = 0u64;
        while (result < source.indices) {
            rename_output_source(bindings,host,OutputSourcePart::TaskResult,result);
            result += 1u64;
        }
    }
}

address borrow_edge_condition(BorrowEdgeGroup group,address edge) on cpu {
    return unsafe_address(address_bits(edge)+group.condition);
}

extern "C" i32 compare_loop_borrow_key(address left,address right) on cpu {
    let a=unsafe_position<BorrowLoopInput>(left);
    let b=unsafe_position<BorrowLoopInput>(right);
    if(a.level!=b.level){return a.level<b.level ? i32(-1) : i32(1);}
    return a.index==b.index ? i32(0) : a.index<b.index ? i32(-1) : i32(1);
}

extern "C" void copy_loop_borrow_key(address source,address output) on cpu {
    unsafe_position<BorrowLoopInput>(output)=unsafe_position<BorrowLoopInput>(source);
}

struct BorrowEdgeClone { usize condition; cfn<void,address,address> key; };

extern "C" void clone_borrow_edge_payload(address context,address source,address output) on cpu {
    let clone=unsafe_position<BorrowEdgeClone>(context);
    if(clone.key!=cfn<void,address,address>()){clone.key(source,output);}
    else{RtlMoveMemory(output,source,clone.condition);}
    let path=unsafe_position<address>(unsafe_address(address_bits(source)+clone.condition));
    clause_retain(path);
    unsafe_position<address>(unsafe_address(address_bits(output)+clone.condition))=path;
}

extern "C" void clone_borrow_edge_tree(BorrowEdgeGroup source,address output,cfn<void,address,address> key) on cpu {
    let clone=BorrowEdgeClone(source.condition,key);
    ordered_tree_clone_owned(source.tree,output,source.stride,address_of(clone),c_function(clone_borrow_edge_payload));
}

extern "C" void release_borrow_edge_payload(address edge,usize condition,cfn<void,address> key) on cpu {
    if(key!=cfn<void,address>()){key(edge);}
    clause_release(unsafe_position<address>(unsafe_address(address_bits(edge)+condition)));
}

extern "C" address take_borrow_edge(BorrowEdgeGroup group,address edge,cfn<void,address> key) on cpu
    requires nonzero(group.stride) {
    if(edge==address()){return address();}
    let path=unsafe_position<address>(borrow_edge_condition(group,edge));
    if(key!=cfn<void,address>()){key(edge);}
    ordered_tree_erase_slot(group.tree,group.stride,edge);
    return path;
}

extern "C" void release_borrow_edge_tail(BorrowEdgeGroup group,address cursor,cfn<void,address> key) on cpu {
    address edge=ordered_tree_step(group.tree,group.stride,cursor,0);
    while(edge!=address()){
        release_borrow_edge_payload(edge,group.condition,key);
        edge=ordered_tree_step(group.tree,group.stride,cursor,0);
    }
    fact_tree_clear(group.tree);
}

extern "C" void release_borrow_edge_tree(BorrowEdgeGroup group,cfn<void,address> key) on cpu {
    FactCursor cursor=ordered_tree_cursor(group.tree,group.stride);
    release_borrow_edge_tail(group,address_of(cursor),key);
}

u32 write_borrow_edge(BorrowEdgeGroup group,OrderedPlace place,address key,address incoming,BorrowEdgeMode mode,
    BorrowEdgeMerge host) on cpu requires nonzero(group.stride)
    requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) {
    address value = incoming;
    if (place.entry != address()) {
        address current = borrow_edge_condition(group,place.entry);
        address combined = host.clauses.either(unsafe_position<address>(current),value);
        clause_release(value);
        value = combined;
    }
    if (mode == BorrowEdgeMode::Canonical && place.entry != address()) {
        address result = host.clauses.canonical(value);
        clause_release(value);
        value = result;
    }
    if (mode == BorrowEdgeMode::Normalized) {
        address result = host.clauses.normalized(host.normal,value);
        clause_release(value);
        value = result;
    }
    if (place.entry != address()) {
        address current = borrow_edge_condition(group,place.entry);
        clause_release(unsafe_position<address>(current));
        unsafe_position<address>(current) = value;
        return 0;
    }
    address slot = ordered_tree_insert_slot(group.tree,group.stride,place.parent,place.order);
    host.key(key,slot);
    unsafe_position<address>(borrow_edge_condition(group,slot)) = value;
    return 1;
}

extern "C" u32 merge_borrow_edge(BorrowEdgeGroup group,address key,address when,BorrowEdgeMode mode,BorrowEdgeMerge host) on cpu
    requires nonzero(group.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) {
    address incoming = unsafe_position<address>(when);
    clause_retain(incoming);
    let place = ordered_tree_seek(group.tree,group.stride,key,host.compare);
    return write_borrow_edge(group,place,key,incoming,mode,host);
}

extern "C" void normalize_borrow_contract(address owner,usize stride,usize condition,
    BorrowContractHost host,BorrowEdgeMerge merge) on cpu
    requires nonzero(stride)
    requires nonzero(host.sources) requires nonzero(host.project)
    requires nonzero(host.origin) requires nonzero(host.relation) requires nonzero(host.release_key)
    requires nonzero(merge.compare) requires nonzero(merge.key)
    requires nonzero(merge.clauses.either) requires nonzero(merge.clauses.canonical)
    requires nonzero(merge.clauses.normalized) {
    address tree=host.sources(owner);
    OrderedTree previous=unsafe_position<OrderedTree>(tree);
    unsafe_position<OrderedTree>(tree)=OrderedTree(address(),0u64,0u64,0u64);
    BorrowEdgeGroup group=BorrowEdgeGroup(tree,stride,condition);
    address original=address_of(previous);
    FactCursor cursor=ordered_tree_cursor(original,stride);
    while(true){
        address edge=ordered_tree_step(original,stride,address_of(cursor),0);
        if(edge==address()){break;}
        BorrowContractSource source=host.project(edge);
        if(source.origin!=address()){host.origin(merge.normal,source.origin);}
        if(source.relation!=address()){host.relation(merge.normal,source.relation);}
        if(source.first!=address()){normalize_borrow_contract(source.first,stride,condition,host,merge);}
        if(source.second!=address()){normalize_borrow_contract(source.second,stride,condition,host,merge);}
        for(sequence in 0..3){
            BorrowContractSpan children=source.children[sequence];
            usize index=0u64;
            while(index<children.count){
                address child=unsafe_address(address_bits(children.data)+index*children.stride);
                normalize_borrow_contract(child,stride,condition,host,merge);
                index+=1u64;
            }
        }
        OrderedPlace place=ordered_tree_seek(tree,stride,edge,merge.compare);
        address when=unsafe_position<address>(borrow_edge_condition(group,edge));
        if(write_borrow_edge(group,place,edge,when,BorrowEdgeMode::Normalized,merge)==0){
            host.release_key(edge);
        }
    }
    fact_tree_clear(original);
}

extern "C" void union_borrow_edges(BorrowEdgeGroup group,BorrowEdgeGroup source,address path,BorrowEdgeMerge host) on cpu
    requires nonzero(group.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) {
    FactCursor cursor = ordered_tree_cursor(source.tree,source.stride);
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(source.tree,source.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        address incoming = unsafe_position<address>(borrow_edge_condition(source,edge));
        if (path == address()) {
            clause_retain(incoming);
        } else {
            incoming = host.clauses.both(incoming,unsafe_position<address>(path));
        }
        OrderedPlace place = ordered_tree_seek_next(group.tree,group.stride,edge,position,host.compare);
        write_borrow_edge(group,place,edge,incoming,BorrowEdgeMode::Union,host);
    }
}

extern "C" void union_selected_borrow_sources(BorrowEdgeGroup source,BorrowEdgeMerge host,
    BorrowSourceSelection selection) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(selection.accept) requires nonzero(selection.destination)
{
    FactCursor cursor = ordered_tree_cursor(source.tree,source.stride);
    address destination = address();
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(source.tree,source.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        if (selection.accept(selection.context,edge) == 0) { continue; }
        if (destination == address()) { destination = selection.destination(selection.context); }
        address incoming = unsafe_position<address>(borrow_edge_condition(source,edge));
        clause_retain(incoming);
        OrderedPlace place = ordered_tree_seek_next(destination,source.stride,edge,position,host.compare);
        let output = BorrowEdgeGroup(destination,source.stride,source.condition);
        write_borrow_edge(output,place,edge,incoming,BorrowEdgeMode::Union,host);
    }
}

address read_write_visibility(address remaining,ReadWritePaths paths) on cpu {
    address visible = paths.written;
    if (remaining != address()) {
        visible = paths.written == address() ? remaining
            : combine_clause_both(remaining,paths.written);
    }
    return visible;
}

void finish_read_write(inout address remaining,ReadWritePaths paths,address visible) on cpu {
    if (remaining != address() && paths.written != address()) {
        clause_release(visible);
    }
    if (paths.unwritten == address()) { return; }
    if (remaining == address()) {
        clause_retain(paths.unwritten);
        remaining = paths.unwritten;
    } else {
        address earlier = combine_clause_both(remaining,paths.unwritten);
        clause_release(remaining);
        remaining = earlier;
    }
}

extern "C" void merge_borrow_output(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
{
    address visible = read_write_visibility(remaining,paths);
    address path = visible == address() ? address() : address_of(visible);
    union_borrow_edges(output.sources,input.sources,path,
        BorrowEdgeMerge(host.clauses,host.sources.compare,host.sources.key,address()));
    union_borrow_edges(output.inputs,input.inputs,path,
        BorrowEdgeMerge(host.clauses,host.inputs.compare,host.inputs.key,address()));
    union_borrow_edges(output.calls,input.calls,path,
        BorrowEdgeMerge(host.clauses,host.calls.compare,host.calls.key,address()));
    union_borrow_edges(output.reads,input.reads,path,
        BorrowEdgeMerge(host.clauses,host.reads.compare,host.reads.key,address()));
    finish_read_write(remaining,paths,visible);
}

void merge_owned_borrow_edges(BorrowEdgeGroup output,address owner,address path,
    BorrowEdgeMerge host,cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(release_key)
{
    if (unsafe_position<OrderedTree>(output.tree).count == 0u64) {
        if (path != address()) {
            let group = BorrowEdgeGroup(owner,output.stride,output.condition);
            restrict_borrow_edges(group,unsafe_position<address>(path),host.clauses.both);
        }
        fact_tree_clear(output.tree);
        unsafe_position<OrderedTree>(output.tree) = unsafe_position<OrderedTree>(owner);
        unsafe_position<OrderedTree>(owner) = OrderedTree(address(),0u64,0u64,0u64);
        return;
    }

    FactCursor rows = ordered_tree_cursor(owner,output.stride);
    u64 position = 0u64;
    while (true) {
        address edge = ordered_tree_step(owner,output.stride,address_of(rows),0);
        if (edge == address()) { break; }
        address incoming = unsafe_position<address>(borrow_edge_condition(output,edge));
        if (path != address()) {
            address matched = host.clauses.both(incoming,unsafe_position<address>(path));
            clause_release(incoming);
            incoming = matched;
        }
        OrderedPlace place = ordered_tree_seek_next(output.tree,output.stride,edge,position,host.compare);
        if (write_borrow_edge(output,place,edge,incoming,BorrowEdgeMode::Union,host) == 0) {
            release_key(edge);
        }
    }
    fact_tree_clear(owner);
}

extern "C" void merge_evaluated_borrow_edges(BorrowEdgeGroup output,usize count,address expansions,usize expanded_count,
    address context,BorrowEdgeMerge host,cfn<EvaluatedBorrowEdge,address,usize,u32> evaluate,cfn<void,address,address> move_key,
    cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(evaluate) requires nonzero(move_key) requires nonzero(release_key)
{
    BorrowEdgeMerge move_sources = BorrowEdgeMerge(host.clauses,host.compare,move_key,host.normal);
    usize index = 0u64;
    usize expansion = 0u64;
    usize binding = 0u64;
    BorrowExpansion next = expanded_count == 0u64 ? BorrowExpansion(count,0u64) : unsafe_position<BorrowExpansion>(expansions);
    while (index < count) {
        let expanded = index == next.edge;
        usize selected = index;
        if (expanded) {
            if (binding == next.end) {
                expansion += 1u64;
                next = expansion == expanded_count ? BorrowExpansion(count,0u64)
                    : unsafe_position<BorrowExpansion>(unsafe_address(address_bits(expansions) + expansion * size_of<BorrowExpansion>()));
                index += 1u64;
                continue;
            }
            selected = binding;
            binding += 1u64;
        } else {
            index += 1u64;
        }

        EvaluatedBorrowEdge edge = evaluate(context,selected,u32(expanded));
        if (edge.borrowed == address()) {
            merge_owned_borrow_edges(output,address_of(edge.owned),edge.path,move_sources,release_key);
        } else {
            BorrowEdgeGroup source = BorrowEdgeGroup(edge.borrowed,output.stride,output.condition);
            union_borrow_edges(output,source,edge.path,host);
        }
    }
}

void restrict_borrow_edges(BorrowEdgeGroup group,address condition,cfn<address,address,address> both) on cpu
    requires nonzero(both) {
    FactCursor cursor = ordered_tree_cursor(group.tree,group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        address current = borrow_edge_condition(group,edge);
        address previous = unsafe_position<address>(current);
        unsafe_position<address>(current) = both(previous,condition);
        clause_release(previous);
    }
}

extern "C" void restrict_borrow_output(BorrowOutputShape output,address path,cfn<address,address,address> both) on cpu
    requires nonzero(both) {
    address condition = unsafe_position<address>(path);
    restrict_borrow_edges(output.sources,condition,both);
    restrict_borrow_edges(output.inputs,condition,both);
    restrict_borrow_edges(output.calls,condition,both);
    restrict_borrow_edges(output.reads,condition,both);
}

void move_borrow_output(BorrowOutputShape output,BorrowOutputShape input,address path,
    BorrowOutputMerge host,BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    merge_owned_borrow_edges(output.sources,input.sources.tree,path,
        BorrowEdgeMerge(host.clauses,host.sources.compare,host.sources.key,address()),drop.sources);
    merge_owned_borrow_edges(output.inputs,input.inputs.tree,path,
        BorrowEdgeMerge(host.clauses,host.inputs.compare,host.inputs.key,address()),drop.inputs);
    merge_owned_borrow_edges(output.calls,input.calls.tree,path,
        BorrowEdgeMerge(host.clauses,host.calls.compare,host.calls.key,address()),drop.calls);
    merge_owned_borrow_edges(output.reads,input.reads.tree,path,
        BorrowEdgeMerge(host.clauses,host.reads.compare,host.reads.key,address()),drop.reads);
}

extern "C" void move_borrow_write(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    address visible = read_write_visibility(remaining,paths);
    address path = visible == address() ? address() : address_of(visible);
    move_borrow_output(output,input,path,host,drop);
    finish_read_write(remaining,paths,visible);
}

extern "C" void project_borrow_sources(BorrowOutputShape output,BorrowEdgeGroup source,address context,
    BorrowOutputMerge host,BorrowOutputDrop drop,cfn<void,address,address,address,inout<ProjectedBorrowTrees>> map) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads) requires nonzero(map)
{
    FactCursor input = ordered_tree_cursor(source.tree,source.stride);
    let empty = OrderedTree(address(),0u64,0u64,0u64);
    ProjectedBorrowTrees value = ProjectedBorrowTrees(empty,empty,empty,empty);
    let trees = BorrowOutputShape(
        BorrowEdgeGroup(address_of(value.inputs),output.inputs.stride,output.inputs.condition),
        BorrowEdgeGroup(address_of(value.calls),output.calls.stride,output.calls.condition),
        BorrowEdgeGroup(address_of(value.reads),output.reads.stride,output.reads.condition),
        BorrowEdgeGroup(address_of(value.sources),output.sources.stride,output.sources.condition));
    while (true) {
        let origin = ordered_tree_step(source.tree,source.stride,address_of(input),0);
        if (origin == address()) { return; }
        let path = borrow_edge_condition(source,origin);
        map(context,origin,path,value);
        move_borrow_output(output,trees,path,host,drop);
    }
}

extern "C" void replay_borrow_sources(BorrowEdgeGroup output,BorrowEdgeGroup source,address context,
    BorrowEdgeMerge host,cfn<void,address> drop,cfn<void,address,address,address,inout<OrderedTree>> read) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) requires nonzero(read)
{
    FactCursor input = ordered_tree_cursor(source.tree,source.stride);
    OrderedTree value = OrderedTree(address(),0u64,0u64,0u64);
    while (true) {
        let origin = ordered_tree_step(source.tree,source.stride,address_of(input),0);
        if (origin == address()) { return; }
        let path = borrow_edge_condition(source,origin);
        read(context,origin,path,value);
        merge_owned_borrow_edges(output,address_of(value),path,host,drop);
    }
}

extern "C" void move_replayed_source_write(inout address remaining,ReadWritePaths paths,
    BorrowEdgeGroup output,address incoming,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop)
{
    address visible = read_write_visibility(remaining,paths);
    address path = visible == address() ? address() : address_of(visible);
    merge_owned_borrow_edges(output,incoming,path,host,drop);
    finish_read_write(remaining,paths,visible);
}

extern "C" void finish_replayed_source_history(inout address earlier,
    BorrowEdgeGroup initial,address writes,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(initial.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop)
{
    if (earlier != address()) {
        restrict_borrow_edges(initial,earlier,host.clauses.both);
        clause_release(earlier);
        earlier = address();
    }
    merge_owned_borrow_edges(initial,writes,address(),host,drop);
    unsafe_position<OrderedTree>(writes) = unsafe_position<OrderedTree>(initial.tree);
    unsafe_position<OrderedTree>(initial.tree) = OrderedTree(address(),0u64,0u64,0u64);
}

extern "C" void finish_borrow_history(inout address earlier,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
{
    if (earlier != address()) {
        restrict_borrow_output(output,address_of(earlier),host.clauses.both);
        clause_release(earlier);
        earlier = address();
    }
    move_borrow_output(output,input,address(),host,drop);
}

enum BorrowReachWorkKind:u32 { Group=0; Children=1; LeavePath=2; };

struct BorrowReachWork {
    BorrowReachWorkKind kind;
    BorrowInquiry inquiry;
    BorrowEdgeGroup group;
    FactCursor cursor;
    address source;
    usize index;
    usize limit;
    u32 sources;
};

struct BorrowReachBuffer { address records; usize count; usize capacity; };
struct BorrowReachPath { address when; address value; };

struct BorrowReachWalk {
    BorrowReachBuffer work;
    BorrowReachBuffer paths;
    address root;
    u32 root_ready;
    usize resolved;
};

address borrow_reach_slot(BorrowReachBuffer buffer,usize index,usize stride) on cpu {
    return unsafe_address(address_bits(buffer.records)+index*stride);
}

address append_borrow_reach_slot(inout BorrowReachBuffer buffer,usize stride) on cpu requires nonzero(stride) {
    if(buffer.count==buffer.capacity){
        if(buffer.capacity>9223372036854775807u64/stride/2u64){abort();}
        usize capacity=buffer.capacity==0u64?8u64:buffer.capacity*2u64;
        let heap=GetProcessHeap();
        address records=buffer.records==address()?HeapAlloc(heap,0,capacity*stride):
            HeapReAlloc(heap,0,buffer.records,capacity*stride);
        if(records==address()){abort();}
        buffer.records=records;
        buffer.capacity=capacity;
    }
    let slot=borrow_reach_slot(buffer,buffer.count,stride);
    buffer.count+=1u64;
    return slot;
}

void push_borrow_reach_work(inout BorrowReachWalk walk,BorrowReachWork value) on cpu {
    let slot=append_borrow_reach_slot(walk.work,size_of<BorrowReachWork>());
    unsafe_position<BorrowReachWork>(slot)=value;
}

BorrowReachWork plain_borrow_reach_work(BorrowReachWorkKind kind,BorrowInquiry inquiry,address source) on cpu {
    return BorrowReachWork(kind,inquiry,BorrowEdgeGroup(address(),0u64,0u64),FactCursor(0u64,0u64),source,0u64,0u64,0);
}

void push_borrow_reach_path(inout BorrowReachWalk walk,address when) on cpu {
    let slot=append_borrow_reach_slot(walk.paths,size_of<BorrowReachPath>());
    unsafe_position<BorrowReachPath>(slot)=BorrowReachPath(when,address());
}

void pop_borrow_reach_path(inout BorrowReachWalk walk) on cpu {
    walk.paths.count-=1u64;
    if(walk.resolved>walk.paths.count){
        walk.resolved=walk.paths.count;
        let slot=borrow_reach_slot(walk.paths,walk.paths.count,size_of<BorrowReachPath>());
        clause_release(unsafe_position<BorrowReachPath>(slot).value);
    }
}

address resolve_borrow_reach_path(inout BorrowReachWalk walk,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible) {
    if(walk.root_ready==0){
        let slot=host.initial(host.context);
        if(slot!=address()){walk.root=unsafe_position<address>(slot);}
        walk.root_ready=1;
    }
    address value=walk.root;
    if(walk.resolved!=0u64){
        let previous=borrow_reach_slot(walk.paths,walk.resolved-1u64,size_of<BorrowReachPath>());
        value=unsafe_position<BorrowReachPath>(previous).value;
    }
    while(walk.resolved<walk.paths.count){
        let slot=borrow_reach_slot(walk.paths,walk.resolved,size_of<BorrowReachPath>());
        if(value!=address()){
            value=host.both(value,unsafe_position<BorrowReachPath>(slot).when);
            if(host.possible(value)==0){clause_release(value);value=address();}
        }
        unsafe_position<BorrowReachPath>(slot).value=value;
        walk.resolved+=1u64;
    }
    return value;
}

void queue_borrow_reach_group(inout BorrowReachWalk walk,BorrowEdgeGroup group,BorrowInquiry inquiry,u32 sources) on cpu {
    if(unsafe_position<OrderedTree>(group.tree).count==0u64){return;}
    let cursor=ordered_tree_cursor(group.tree,group.stride);
    push_borrow_reach_work(walk,BorrowReachWork(BorrowReachWorkKind::Group,inquiry,group,cursor,address(),0u64,0u64,sources));
}

bool queue_borrow_reach_groups(inout BorrowReachWalk walk,BorrowOutputShape shape,BorrowInquiry inquiry) on cpu {
    if(inquiry==BorrowInquiry::Pending){
        if(unsafe_position<OrderedTree>(shape.inputs.tree).count!=0u64||
            unsafe_position<OrderedTree>(shape.calls.tree).count!=0u64||
            unsafe_position<OrderedTree>(shape.reads.tree).count!=0u64){return true;}
    }
    queue_borrow_reach_group(walk,shape.sources,inquiry,1);
    if(inquiry==BorrowInquiry::PendingInPath){
        queue_borrow_reach_group(walk,shape.reads,inquiry,0);
        queue_borrow_reach_group(walk,shape.calls,inquiry,0);
        queue_borrow_reach_group(walk,shape.inputs,inquiry,0);
    }
    return false;
}

bool inspect_borrow_reach_source(
    inout BorrowReachWalk walk,address source,BorrowInquiry inquiry,BorrowReachHost host
) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) {
    let shape=host.describe(source);
    if(inquiry==BorrowInquiry::RelationReference){
        if(shape.kind==BorrowReachSourceKind::Relation){
            return host.leaf(host.context,source,BorrowReachLeaf::RelationReference)!=0;
        }
        if(shape.kind==BorrowReachSourceKind::Child||
            ((shape.kind==BorrowReachSourceKind::Position||shape.kind==BorrowReachSourceKind::Contents)&&
             shape.root!=BorrowReachRoot::Other)){
            return queue_borrow_reach_groups(walk,host.child(source,BorrowReachChild::Single,0u64),inquiry);
        }
        return false;
    }
    if(shape.kind==BorrowReachSourceKind::Unresolved){
        return inquiry==BorrowInquiry::Unresolved&&resolve_borrow_reach_path(walk,host)!=address();
    }
    if(shape.kind==BorrowReachSourceKind::Relation){
        if(inquiry==BorrowInquiry::Pending){return host.leaf(host.context,source,BorrowReachLeaf::RelationPending)!=0;}
        if(inquiry==BorrowInquiry::Content){return host.leaf(host.context,source,BorrowReachLeaf::RelationContent)!=0;}
        let leaf=inquiry==BorrowInquiry::Local?BorrowReachLeaf::RelationLocal:BorrowReachLeaf::RelationUnresolved;
        return host.leaf(host.context,source,leaf)!=0&&resolve_borrow_reach_path(walk,host)!=address();
    }
    if(shape.kind==BorrowReachSourceKind::Contents){
        if(inquiry==BorrowInquiry::Pending){return host.leaf(host.context,source,BorrowReachLeaf::OriginPending)!=0;}
        if(inquiry==BorrowInquiry::Content){return true;}
        if(inquiry==BorrowInquiry::Unresolved){
            return (host.leaf(host.context,source,BorrowReachLeaf::OriginLocal)!=0||
                host.leaf(host.context,source,BorrowReachLeaf::OriginUnresolved)!=0)&&resolve_borrow_reach_path(walk,host)!=address();
        }
        return false;
    }
    if(shape.kind==BorrowReachSourceKind::Position){
        if(inquiry==BorrowInquiry::Pending){return host.leaf(host.context,source,BorrowReachLeaf::OriginPending)!=0;}
        if(inquiry==BorrowInquiry::Content){return host.leaf(host.context,source,BorrowReachLeaf::OriginContent)!=0;}
        if(shape.root==BorrowReachRoot::Dataset||shape.root==BorrowReachRoot::Derived||
            (inquiry==BorrowInquiry::Unresolved&&shape.root==BorrowReachRoot::Resource)){
            return queue_borrow_reach_groups(walk,host.child(source,BorrowReachChild::Single,0u64),inquiry);
        }
        return inquiry==BorrowInquiry::Local&&host.leaf(host.context,source,BorrowReachLeaf::OriginLocal)!=0&&
            resolve_borrow_reach_path(walk,host)!=address();
    }
    if(shape.kind==BorrowReachSourceKind::Task){
        BorrowReachWork children=plain_borrow_reach_work(BorrowReachWorkKind::Children,inquiry,source);
        children.limit=shape.outputs+2u64;
        push_borrow_reach_work(walk,children);
        return false;
    }
    if(shape.kind==BorrowReachSourceKind::TaskOutput){
        if(inquiry==BorrowInquiry::Pending&&shape.returned==0){return true;}
        return queue_borrow_reach_groups(walk,host.child(source,BorrowReachChild::Single,0u64),inquiry);
    }
    if(shape.kind==BorrowReachSourceKind::Child){
        return queue_borrow_reach_groups(walk,host.child(source,BorrowReachChild::Single,0u64),inquiry);
    }
    return false;
}

bool run_borrow_reach_walk(inout BorrowReachWalk walk,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) {
    while(walk.work.count!=0u64){
        walk.work.count-=1u64;
        let slot=borrow_reach_slot(walk.work,walk.work.count,size_of<BorrowReachWork>());
        BorrowReachWork pending=unsafe_position<BorrowReachWork>(slot);
        if(pending.kind==BorrowReachWorkKind::LeavePath){
            pop_borrow_reach_path(walk);
            continue;
        }
        if(pending.kind==BorrowReachWorkKind::Children){
            let part=pending.index==0u64?BorrowReachChild::Captures:
                (pending.index==1u64?BorrowReachChild::Initialized:BorrowReachChild::Output);
            let index=pending.index<2u64?0u64:pending.index-2u64;
            pending.index+=1u64;
            if(pending.index<pending.limit){push_borrow_reach_work(walk,pending);}
            if(queue_borrow_reach_groups(walk,host.child(pending.source,part,index),pending.inquiry)){return true;}
            continue;
        }

        let edge=ordered_tree_step(pending.group.tree,pending.group.stride,address_of(pending.cursor),0);
        if(edge==address()){continue;}
        push_borrow_reach_work(walk,pending);
        if(pending.inquiry==BorrowInquiry::Pending||pending.inquiry==BorrowInquiry::Content||
            pending.inquiry==BorrowInquiry::RelationReference){
            if(inspect_borrow_reach_source(walk,edge,pending.inquiry,host)){return true;}
            continue;
        }

        let when=unsafe_position<address>(borrow_edge_condition(pending.group,edge));
        push_borrow_reach_path(walk,when);
        if(pending.inquiry==BorrowInquiry::PendingInPath){
            let found=resolve_borrow_reach_path(walk,host)!=address();
            pop_borrow_reach_path(walk);
            if(found&&(pending.sources==0||inspect_borrow_reach_source(walk,edge,BorrowInquiry::Pending,host))){
                return true;
            }
        }else{
            push_borrow_reach_work(walk,plain_borrow_reach_work(BorrowReachWorkKind::LeavePath,pending.inquiry,address()));
            if(inspect_borrow_reach_source(walk,edge,pending.inquiry,host)){return true;}
        }
    }
    return false;
}

bool active_borrow_reach_group(BorrowEdgeGroup group,cfn<u32,address> possible) on cpu requires nonzero(possible) {
    FactCursor cursor=ordered_tree_cursor(group.tree,group.stride);
    while(true){
        let edge=ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if(edge==address()){return false;}
        if(possible(unsafe_position<address>(borrow_edge_condition(group,edge)))!=0){return true;}
    }
}

void release_borrow_reach_walk(inout BorrowReachWalk walk) on cpu {
    while(walk.paths.count!=0u64){pop_borrow_reach_path(walk);}
    let heap=GetProcessHeap();
    if(walk.paths.records!=address()){HeapFree(heap,0,walk.paths.records);}
    if(walk.work.records!=address()){HeapFree(heap,0,walk.work.records);}
}

extern "C" u32 query_borrow_reachability(BorrowOutputShape shape,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) {
    if(inquiry==BorrowInquiry::Active){
        return active_borrow_reach_group(shape.sources,host.possible)||
            active_borrow_reach_group(shape.inputs,host.possible)||
            active_borrow_reach_group(shape.calls,host.possible)||
            active_borrow_reach_group(shape.reads,host.possible)?1:0;
    }
    let empty=BorrowReachBuffer(address(),0u64,0u64);
    BorrowReachWalk walk=BorrowReachWalk(empty,empty,address(),0,0u64);
    let found=queue_borrow_reach_groups(walk,shape,inquiry)||run_borrow_reach_walk(walk,host);
    release_borrow_reach_walk(walk);
    return found?1:0;
}

extern "C" u32 query_borrow_source(address source,BorrowInquiry inquiry,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) {
    let empty=BorrowReachBuffer(address(),0u64,0u64);
    BorrowReachWalk walk=BorrowReachWalk(empty,empty,address(),0,0u64);
    let found=inspect_borrow_reach_source(walk,source,inquiry,host)||run_borrow_reach_walk(walk,host);
    release_borrow_reach_walk(walk);
    return found?1:0;
}

extern "C" BorrowVisibility classify_borrow_source(address source,BorrowReachHost host) on cpu
    requires nonzero(host.initial) requires nonzero(host.both) requires nonzero(host.possible)
    requires nonzero(host.describe) requires nonzero(host.child) requires nonzero(host.leaf) {
    if(query_borrow_source(source,BorrowInquiry::RelationReference,host)!=0){return BorrowVisibility::Carried;}
    if(query_borrow_source(source,BorrowInquiry::Local,host)!=0){return BorrowVisibility::Local;}
    return BorrowVisibility::Public;
}

void visit_borrow_output_group(BorrowEdgeGroup group,BorrowCallPart part,usize offset,address context,
    cfn<void,address,BorrowCallPart,address> visit) on cpu requires nonzero(visit) {
    FactCursor cursor = ordered_tree_cursor(group.tree,group.stride);
    while (true) {
        address edge = ordered_tree_step(group.tree,group.stride,address_of(cursor),0);
        if (edge == address()) { return; }
        visit(context,part,unsafe_address(address_bits(edge)+offset));
    }
}

extern "C" void bind_borrow_output(BorrowOutputShape shape,u32 rename_sources,BorrowOutputHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.rename_source) {
    visit_borrow_output_group(shape.inputs,BorrowCallPart::Inputs,shape.inputs.condition,host.context,host.collect);
    visit_borrow_output_group(shape.calls,BorrowCallPart::Calls,shape.calls.condition,host.context,host.collect);
    visit_borrow_output_group(shape.reads,BorrowCallPart::Reads,shape.reads.condition,host.context,host.collect);
    visit_borrow_output_group(shape.sources,BorrowCallPart::Sources,shape.sources.condition,host.context,host.collect);
    host.project(host.context);
    visit_borrow_output_group(shape.inputs,BorrowCallPart::Inputs,0u64,host.context,host.restore);
    visit_borrow_output_group(shape.calls,BorrowCallPart::Calls,0u64,host.context,host.restore);
    visit_borrow_output_group(shape.reads,BorrowCallPart::Reads,0u64,host.context,host.restore);
    if (rename_sources == 0) {
        visit_borrow_output_group(shape.sources,BorrowCallPart::Sources,0u64,host.context,host.restore);
    } else {
        visit_borrow_output_group(shape.sources,BorrowCallPart::Sources,0u64,host.context,host.rename_source);
    }
}

extern "C" void map_call_borrows(BorrowCallCounts counts, BorrowCallHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.map_source) {
    if (counts.inputs != 0u64) { host.collect(host.context, BorrowCallPart::Inputs); }
    if (counts.calls != 0u64) { host.collect(host.context, BorrowCallPart::Calls); }
    if (counts.reads != 0u64) { host.collect(host.context, BorrowCallPart::Reads); }
    if (counts.sources != 0u64) { host.collect(host.context, BorrowCallPart::Sources); }
    host.project(host.context);
    if (counts.inputs != 0u64) { host.restore(host.context, BorrowCallPart::Inputs); }
    if (counts.calls != 0u64) { host.restore(host.context, BorrowCallPart::Calls); }
    if (counts.reads != 0u64) { host.restore(host.context, BorrowCallPart::Reads); }
    usize source = 0u64;
    while (source < counts.sources) {
        host.map_source(host.context);
        source += 1u64;
    }
}

extern "C" AddressViolation validate_address_requirements(AddressRequirements required, AddressRequirementHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.valid_layout) requires nonzero(host.blink_storage)
    requires nonzero(host.writable) requires nonzero(host.initialized) requires nonzero(host.possible)
    requires nonzero(host.applies) {
    while (true) {
        let source = host.next(host.context);
        if (source == AddressSourceKind::End) { return AddressViolation::None; }
        if (source != AddressSourceKind::Position) { continue; }
        AddressViolation failure = AddressViolation::None;
        if (host.valid_layout(host.context) == 0) { failure = AddressViolation::Layout; }
        else if (required.atomic != 0 && host.blink_storage(host.context) != 0) { failure = AddressViolation::Atomic; }
        else if (required.writable != 0 && host.writable(host.context) == 0) { failure = AddressViolation::ReadOnly; }
        else if (required.initialized != 0 && host.initialized(host.context) == 0) { failure = AddressViolation::Uninitialized; }
        if (failure == AddressViolation::None || host.possible(host.context) == 0) { continue; }
        return host.applies(host.context) != 0 ? failure : AddressViolation::Inactive;
    }
}

extern "C" u32 seed_memory_regions(RegionSeed seed, RegionSeedHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.reserve) requires nonzero(host.emit) {
    if (seed.kind == RegionSeedKind::External) { return 0; }
    if (seed.materialize == 0) { return 1; }
    let count = min(seed.parts, seed.kind == RegionSeedKind::Resource ? seed.words : seed.positions);
    if (count == 0u64) { return 1; }
    host.reserve(host.context, count);
    usize slot = 0u64;
    while (slot < count) {
        let part = host.part(host.context, slot);
        host.emit(host.context, slot, RegionBytes(part.word, 0, part.size));
        slot += 1u64;
    }
    return 1;
}

extern "C" u32 project_memory_regions(address origin, usize parts, u32 parent_size, RegionSpan parent,
    RegionHost host) on cpu
    requires nonzero(host.part) requires nonzero(host.region) requires nonzero(host.emit) requires nonzero(host.finish) {
    usize slot=0u64;
    while (slot<parts) {
        RegionBytes part=host.part(origin,slot);
        u64 limit=u64(part.offset)+u64(part.size);
        if (limit>u64(parent_size)) { return 0; }
        usize at=parent.first;
        while (at<parent.end) {
            RegionBytes region=host.region(parent.regions,at);
            u32 first=part.offset>region.word ? part.offset : region.word;
            u32 region_end=region.word+region.size;
            u32 end=u32(limit)<region_end ? u32(limit) : region_end;
            if (first<end) {
                host.emit(parent.regions,at,RegionBytes(
                    part.word+(first-part.offset),
                    region.offset+(first-region.word),
                    end-first));
            }
            at+=1u64;
        }
        slot+=1u64;
    }
    if (parent.first < parent.end) { host.finish(parent); }
    return 1;
}

u8 scalar_write_mask(u32 width) on cpu {
    return u8((1 << width) - 1);
}

extern "C" u8 region_written_bytes(RegionWriteFacts facts, u32 width) on cpu {
    if (facts.kind == RegionWriteKind::Unrelated) { return u8(0); }
    if (facts.kind == RegionWriteKind::Selected) { return scalar_write_mask(width); }
    i64 offset = i64(facts.offset);
    if (facts.kind == RegionWriteKind::Resource) {
        offset += i64(facts.word) - i64(facts.target);
    }
    let first = max(offset, i64(0));
    let end = min(offset + i64(facts.size), i64(width));
    if (first >= end) { return u8(0); }
    let mask = (1 << u32(end - first)) - 1;
    return u8(mask << u32(first));
}

extern "C" u8 project_address_write_bytes(address position, u32 width, WriteProjectionHost host) on cpu
    requires nonzero(host.distinct_element) requires nonzero(host.position) requires nonzero(host.child)
    requires nonzero(host.regions) requires nonzero(host.region) {
    if (host.distinct_element(host.context, position) != 0) { return u8(0); }
    let view = host.position(host.context, position);
    if (view.kind == WritePositionKind::None) { return u8(0); }
    if (view.kind == WritePositionKind::All) { return scalar_write_mask(width); }
    u8 bytes = u8(0);
    if (view.kind == WritePositionKind::Composite) {
        usize index = 0u64;
        while (index < view.children) {
            bytes |= project_address_write_bytes(host.child(position, index), width, host);
            index += 1u64;
        }
    } else {
        let regions = host.regions(host.context);
        if (regions.present == 0) { return scalar_write_mask(width); }
        usize index = 0u64;
        while (index < regions.count) {
            bytes |= region_written_bytes(host.region(regions.data, position, index), width);
            index += 1u64;
        }
    }
    return bytes;
}

extern "C" u32 collect_memory_effect_sources(CallAccess request, EffectSourceHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.external)
    requires nonzero(host.record) {
    u32 external = 0;
    while (true) {
        let source = host.next(host.context);
        if (source.kind == EffectSourceKind::End) { return external; }
        if (source.kind != EffectSourceKind::Position &&
            (source.kind != EffectSourceKind::External || external != 0)) { continue; }
        if (host.possible(host.context) == 0) { continue; }
        if (external == 0) { external = host.external(host.context); }
        if (source.kind == EffectSourceKind::Position) {
            let access = source.writable != 0 ? request : CallAccess::Read;
            host.record(host.context, access, writes(access) ? 1 : 0);
        }
    }
}

extern "C" OptionalMemoryAccess merge_external_memory_access(OptionalMemoryAccess left, OptionalMemoryAccess right) on cpu {
    if (left.present == 0) { return right; }
    if (right.present != 0 && left.access != right.access) { return OptionalMemoryAccess(CallAccess::InOut, 1); }
    return left;
}

extern "C" OptionalMemoryAccess collect_ir_memory_sources(address known, OptionalMemoryAccess external, CallAccess request,
    IrMemorySourceHost host) on cpu requires nonzero(host.next) requires nonzero(host.external) requires nonzero(host.origin) {
    OptionalMemoryAccess result = external;
    let incoming = OptionalMemoryAccess(request, 1);
    while (true) {
        let source = host.next(host.context);
        if (source.kind == EffectSourceKind::End) { return result; }
        let merged = merge_external_memory_access(result, incoming);
        let needs_external = result.present == 0 || merged.access != result.access;
        if (source.kind != EffectSourceKind::Position &&
            (source.kind != EffectSourceKind::External || !needs_external)) { continue; }
        if (needs_external && host.external(host.context) != 0) { result = merged; }
        if (source.kind == EffectSourceKind::Position) {
            host.origin(host.context, known, source.writable != 0 ? request : CallAccess::Read);
        }
    }
}

extern "C" OptionalMemoryAccess collect_closed_ir_memory(address known, usize count, OptionalMemoryAccess external,
    OptionalMemoryAccess incoming, address context, cfn<void,address,address,usize> origin) on cpu requires nonzero(origin) {
    usize index = 0u64;
    while (index < count) {
        origin(context, known, index);
        index += 1u64;
    }
    return merge_external_memory_access(external, incoming);
}

extern "C" void append_ir_memory_aliases(address known, address aliases, usize count, CallAccess access,
    cfn<MemoryIrRow,address,usize,CallAccess> row) on cpu requires nonzero(row) {
    usize index = 0u64;
    while (index < count) {
        let record = row(aliases, index, access);
        push_memory_effect_record(known, size_of<MemoryIrRow>(), address_of(record));
        index += 1u64;
    }
}

MemoryIrRow recorded_ir_access(address known, usize at) on cpu {
    return unsafe_position<MemoryIrRow>(unsafe_address(address_bits(known) + at * size_of<MemoryIrRow>()));
}

extern "C" u32 contains_ir_memory_record(address known, usize count, MemoryIrRow sought) on cpu {
    usize at = 0u64;
    while (at < count) {
        let record = recorded_ir_access(known, at);
        if (record.kind == sought.kind && record.access == sought.access &&
            record.base == sought.base && record.length == sought.length) { return 1; }
        at += 1u64;
    }
    return 0;
}

MemoryIrRow memory_ir_row(MemoryIrRows rows, usize at, MemoryIrRowsHost host) on cpu
    requires nonzero(host.local) {
    if (at < rows.known_count) { return recorded_ir_access(rows.known, at); }
    let local = host.local(host.context);
    return MemoryIrRow(MemoryIrRowKind::Local, rows.external, local.end - local.length, local.length);
}

bool memory_alias_less(array<u64,3> left, array<u64,3> right) on cpu {
    if (left[0] != right[0]) { return left[0] < right[0]; }
    if (left[1] != right[1]) { return left[1] < right[1]; }
    return left[2] < right[2];
}

struct MemoryAliasCell { OrderedNode links; array<u64,3> key; };
struct MemoryAliasParent { address keys; address parent; };
struct MemoryAliasSearch { usize found; usize parent; i32 order; };

address memory_alias_cell(OrderedTree tree, usize at) on cpu {
    return unsafe_address(address_bits(tree.records) + (at - 1u64) * size_of<MemoryAliasCell>());
}

MemoryAliasSearch find_memory_alias(OrderedTree tree, array<u64,3> key) on cpu {
    usize at = tree.root;
    usize parent = 0u64;
    i32 order = i32(0);
    while (at != 0u64) {
        let cell = unsafe_position<MemoryAliasCell>(memory_alias_cell(tree, at));
        parent = at;
        if (memory_alias_less(key, cell.key)) {
            at = cell.links.left;
            order = i32(-1);
        } else if (memory_alias_less(cell.key, key)) {
            at = cell.links.right;
            order = i32(1);
        } else {
            return MemoryAliasSearch(at, parent, i32(0));
        }
    }
    return MemoryAliasSearch(0u64, parent, order);
}

void insert_memory_alias(address keys, array<u64,3> key) on cpu {
    let place = find_memory_alias(unsafe_position<OrderedTree>(keys), key);
    if (place.found != 0u64) { return; }
    let width = size_of<MemoryAliasCell>();
    let row = ordered_tree_prepare(keys, width);
    unsafe_position<MemoryAliasCell>(row).key = key;
    ordered_tree_publish(keys, width, place.parent, place.order);
}

bool needed_memory_alias(MemoryAliasCollector collector, MemoryIrRow row, array<u64,3> key) on cpu
    requires nonzero(collector.needed) {
    if (find_memory_alias(unsafe_position<OrderedTree>(collector.keys), key).found != 0u64) { return false; }
    address parent = collector.parent;
    while (parent != address()) {
        let state = unsafe_position<MemoryAliasParent>(parent);
        if (find_memory_alias(unsafe_position<OrderedTree>(state.keys), key).found != 0u64) { return false; }
        parent = state.parent;
    }
    return collector.needed(collector.context, row) != 0;
}

void merge_memory_aliases(address output, address incoming) on cpu {
    let tree = unsafe_position<OrderedTree>(incoming);
    if (unsafe_position<OrderedTree>(output).count == 0u64) {
        unsafe_position<OrderedTree>(output) = tree;
        unsafe_position<OrderedTree>(incoming) = OrderedTree(address(), 0u64, 0u64, 0u64);
        return;
    }
    let width = size_of<MemoryAliasCell>();
    usize at = ordered_tree_first(tree, width);
    while (at != 0u64) {
        insert_memory_alias(output, unsafe_position<MemoryAliasCell>(memory_alias_cell(tree, at)).key);
        at = ordered_tree_next(tree, width, at);
    }
}

extern "C" void collect_memory_origin_aliases(MemoryAliasOrigin origin, MemoryAliasCollector collector, MemoryAliasOriginHost host) on cpu
    requires nonzero(collector.needed) requires nonzero(host.possible) requires nonzero(host.borrow) {
    if (origin.kind == MemoryAliasRoot::Other) { return; }
    if (origin.kind != MemoryAliasRoot::Borrow) {
        let data = origin.kind == MemoryAliasRoot::Data;
        let row = MemoryIrRow(data ? MemoryIrRowKind::Data : MemoryIrRowKind::Local, CallAccess::Value, origin.base, origin.length);
        let key = array<u64,3>(data ? 1u64 : 0u64, row.base, row.length);
        if (needed_memory_alias(collector, row, key) && host.possible(host.context) != 0) {
            insert_memory_alias(collector.keys, key);
        }
        return;
    }

    OrderedTree nested = OrderedTree(address(), 0u64, 0u64, 0u64);
    let parent = MemoryAliasParent(collector.keys, collector.parent);
    host.borrow(origin.borrow, MemoryAliasCollector(address_of(nested), address_of(parent), collector.context, collector.needed));
    if (nested.count != 0u64 && host.possible(host.context) != 0) {
        merge_memory_aliases(collector.keys, address_of(nested));
    }
    fact_tree_clear(address_of(nested));
}

extern "C" void collect_memory_borrow_aliases(MemoryAliasCollector collector, MemoryAliasBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.position) {
    while (true) {
        let kind = host.next(host.context);
        if (kind == EffectSourceKind::End) { return; }
        if (kind == EffectSourceKind::Position) { host.position(host.context, collector); }
    }
}

extern "C" void project_memory_aliases(MemoryAliasOrigin origin, MemoryAliasOriginHost host, address context,
    cfn<u32,address,MemoryIrRow> needed, address output, cfn<void,address,MemoryIrRow> emit) on cpu
    requires nonzero(host.possible) requires nonzero(host.borrow) requires nonzero(needed) requires nonzero(emit) {
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    collect_memory_origin_aliases(origin, MemoryAliasCollector(address_of(keys), address(), context, needed), host);
    let width = size_of<MemoryAliasCell>();
    usize at = ordered_tree_first(keys, width);
    while (at != 0u64) {
        let key = unsafe_position<MemoryAliasCell>(memory_alias_cell(keys, at)).key;
        let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
        emit(output, MemoryIrRow(kind, CallAccess::Value, key[1], key[2]));
        at = ordered_tree_next(keys, width, at);
    }
    fact_tree_clear(address_of(keys));
}

extern "C" bool memory_alias_before(address left, address right, address context) on cpu {
    return memory_alias_less(unsafe_position<array<u64,3>>(left), unsafe_position<array<u64,3>>(right));
}

extern "C" void materialize_ir_memory(MemoryIrRows rows, MemoryIrOutput format, address output, MemoryIrRowsHost host) on cpu
    requires nonzero(host.local) requires nonzero(host.emit) {
    let count = rows.known_count + (rows.external_present != 0 ? rows.locals : 0u64);
    if (format == MemoryIrOutput::Call || count < 2u64) {
        usize at = 0u64;
        while (at < count) {
            host.emit(output, memory_ir_row(rows, at, host));
            at += 1u64;
        }
        return;
    }

    // Sort the actual pointer keys in the original alias-type, allocation and length order.
    OrderedTree keys = OrderedTree(address(), 0u64, 0u64, 0u64);
    let width = size_of<array<u64,3>>();
    usize at = 0u64;
    while (at < count) {
        let row = memory_ir_row(rows, at, host);
        let key = array<u64,3>(row.kind == MemoryIrRowKind::Local ? 0u64 : 1u64, row.base, row.length);
        push_memory_effect_record(address_of(keys), width, address_of(key));
        at += 1u64;
    }
    sort_rows<array<u64,3>>(keys.records, keys.count, address(), c_function(memory_alias_before));
    array<u64,3> previous = unsafe_position<array<u64,3>>(keys.records);
    at = 0u64;
    while (at < keys.count) {
        let key = unsafe_position<array<u64,3>>(unsafe_address(address_bits(keys.records) + at * width));
        if (at == 0u64 || memory_alias_less(previous, key)) {
            let kind = key[0] == 0u64 ? MemoryIrRowKind::Local : MemoryIrRowKind::Data;
            host.emit(output, MemoryIrRow(kind, CallAccess::Value, key[1], key[2]));
            previous = key;
        }
        at += 1u64;
    }
    fact_tree_clear(address_of(keys));
}

address memory_ir_item(codec.ir_dataflow::Span span, usize index) on cpu {
    return unsafe_address(address_bits(span.data) + index * span.stride);
}

void publish_pointer_memory(codec.ir_dataflow::Node source, address owner, MemoryIrOwner kind,
    address context, MemoryIrHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.pointer) {
    let value = host.ir.inspect(source);
    if (value.tag == INDEXED_POINTER) {
        let register = unsafe_position<usize>(value.first.data);
        host.pointer(context, owner, kind, register);
    }
}

void publish_reference_memory(codec.ir_dataflow::Node reference, address owner, MemoryIrOwner kind,
    address context, MemoryIrHost host) on cpu requires nonzero(host.ir.inspect) requires nonzero(host.pointer) {
    let value = host.ir.inspect(reference);
    let storage = host.ir.inspect(value.left);
    if (storage.tag == STORAGE_INDEXED) { publish_pointer_memory(storage.left, owner, kind, context, host); }
}

extern "C" void publish_ir_memory(codec.ir_dataflow::Span code, address context, MemoryIrHost host) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.call) requires nonzero(host.pointer) requires nonzero(host.child) {
    usize at = 0u64;
    while (at < code.count) {
        let owner = memory_ir_item(code, at);
        let instruction = host.ir.inspect(codec.ir_dataflow::Node(owner, N_INSTRUCTION));
        let op = instruction.tag;
        if (op == OP_INVOKE) {
            let args = host.call(context, owner);
            usize index = 0u64;
            while (index < args.count) {
                let argument = memory_ir_item(args, index);
                let view = host.ir.inspect(codec.ir_dataflow::Node(argument, N_ARGUMENT));
                if (view.tag == ARGUMENT_REFERENCE) {
                    publish_reference_memory(view.left, argument, MemoryIrOwner::Argument, context, host);
                }
                index += 1u64;
            }
        } else if (op == OP_LOAD_INDEXED || op == OP_STORE_INDEXED || op == OP_ATOMIC) {
            publish_pointer_memory(instruction.left, owner, MemoryIrOwner::Instruction, context, host);
        } else if (op == OP_POSITION_ADDRESS) {
            publish_reference_memory(instruction.left, owner, MemoryIrOwner::Instruction, context, host);
        } else if (op == OP_SCOPE || op == OP_CLEANUP) {
            publish_ir_memory(host.child(owner, 0), context, host);
        } else if (op == OP_BRANCH || op == OP_LOOP_VALUE) {
            publish_ir_memory(host.child(owner, 0), context, host);
            publish_ir_memory(host.child(owner, 1), context, host);
        }
        at += 1u64;
    }
}

extern "C" u32 same_position_resource(address left, address right, ResourceIdentityHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.equal) {
    address a = left;
    address b = right;
    while (true) {
        let x = host.inspect(a);
        let y = host.inspect(b);
        if (x.kind == ResourceIdentityKind::Unknown || x.kind != y.kind ||
            host.equal(x.kind, x.key, y.key) == 0) { return 0; }
        if (x.kind == ResourceIdentityKind::Input || x.kind == ResourceIdentityKind::Data) { return 1; }
        a = x.parent;
        b = y.parent;
    }
}

extern "C" u32 memory_access_conflicts(CallAccess access, AccessConflictHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.possible) requires nonzero(host.held_count)
    requires nonzero(host.held) requires nonzero(host.descendant) requires nonzero(host.region_count)
    requires nonzero(host.region) {
    while (true) {
        let source = host.next(host.context);
        if (source == EffectSourceKind::End) { return 0; }
        if (source != EffectSourceKind::Position || host.possible(host.context) == 0) { continue; }

        // An entire held dataset also covers its elements' owned resources.
        let held_count = host.held_count(host.context);
        usize held_at = 0u64;
        while (held_at < held_count) {
            let held = host.held(host.context, held_at);
            if (held.whole_dataset != 0 && (writes(access) || writes(held.access)) &&
                host.descendant(host.context, held_at) != 0) { return 1; }
            held_at += 1u64;
        }

        let regions = host.region_count(host.context);
        usize at = 0u64;
        while (at < regions) {
            let region = host.region(host.context, at);
            let bytes = u16(region.bytes) >> u16(region.offset);
            let mask = (u16(1) << u16(region.size)) - u16(1);
            if ((bytes & mask) != u16(0)) { return 1; }
            at += 1u64;
        }
    }
}

extern "C" void push_memory_effect_record(address records, usize width, address record) on cpu
    requires nonzero(width) {
    let destination = ordered_tree_prepare(records, width);
    RtlMoveMemory(destination, record, width);
    unsafe_position<OrderedTree>(records).count += 1u64;
}

extern "C" void append_memory_effect_records(address records, address source, usize width) on cpu
    requires nonzero(width) {
    let incoming = unsafe_position<OrderedTree>(source);
    if (incoming.count == 0u64) { return; }
    if (unsafe_position<OrderedTree>(records).count == 0u64) {
        unsafe_position<OrderedTree>(records) = incoming;
        unsafe_position<OrderedTree>(source) = OrderedTree(address(), 0u64, 0u64, 0u64);
        return;
    }
    usize at = 0u64;
    while (at < incoming.count) {
        let record = unsafe_address(address_bits(incoming.records) + at * width);
        push_memory_effect_record(records, width, record);
        at += 1u64;
    }
    fact_tree_clear(source);
}

extern "C" void drop_memory_effect_records(address records, cfn<void,address,usize> release) on cpu
    requires nonzero(release) {
    let current = unsafe_position<OrderedTree>(records);
    if (current.count != 0u64) { release(current.records, current.count); }
    fact_tree_clear(records);
}

extern "C" u8 memory_effect_bytes(MemoryEffectCoverage effect, MemoryEffectCoverageHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.same_element) requires nonzero(host.project) {
    let selects_reads = writes(effect.request);
    if (effect.external_present != 0 && (selects_reads || writes(effect.external))) {
        return scalar_write_mask(effect.width);
    }
    u8 bytes = u8(0);
    usize at = 0u64;
    while (at < effect.count) {
        if ((selects_reads || writes(host.access(host.context, at))) &&
            (effect.outside_element == 0 || host.same_element(host.context, at) == 0)) {
            bytes |= host.project(host.context, at);
        }
        at += 1u64;
    }
    return bytes;
}

u32 exact_written_value(u32 width, u8 all, WrittenValueHost host) on cpu
    requires nonzero(host.regions) requires nonzero(host.region) requires nonzero(host.retain) {
    let count = host.regions(host.context);
    usize at = 0u64;
    u32 exact = 0;
    while (at < count) {
        let region = host.region(host.context, at);
        if (region.bytes != u8(0)) {
            if (region.offset != 0 || region.size != width || region.bytes != all ||
                host.retain(host.context, at) == 0) {
                return 0;
            }
            exact = 1;
        }
        at += 1u64;
    }
    return exact;
}

extern "C" u32 written_memory_value(WrittenValueFacts facts, WrittenValueHost host) on cpu
    requires nonzero(host.access) requires nonzero(host.project) requires nonzero(host.regions)
    requires nonzero(host.region) requires nonzero(host.retain) requires nonzero(host.merge) {
    if (writes(facts.external)) { return 1; }
    let all = scalar_write_mask(facts.width);
    usize at = 0u64;
    while (at < facts.count) {
        if (writes(host.access(host.context, at))) {
            let source = host.project(host.context, at);
            if (source.bytes != u8(0)) {
                u32 exact = 0;
                if (source.proof != 0) { exact = exact_written_value(facts.width, all, host); }
                u64 changed = 0u64;
                u64 kept = 0u64;
                u64 ordered = 0u64;
                u32 partial_integer = 0;
                if (exact == 0 && facts.integer != 0 && source.bytes != all) {
                    u32 byte = 0;
                    while (byte < facts.width) {
                        if ((u32(source.bytes) & (1 << byte)) != 0) {
                            changed |= 255u64 << u64(byte * 8);
                        }
                        byte += 1;
                    }
                    kept = facts.mask & ~changed;
                    ordered = kept ^ facts.bias;
                    partial_integer = 1;
                }
                host.merge(host.context, WrittenValueBits(changed, kept, ordered, exact, partial_integer));
            }
        }
        at += 1u64;
    }
    return 0;
}

extern "C" u32 address_tail(address context,u64 count,u32 size,u32 first,AddressTailHost host) on cpu
 requires nonzero(host.offset) requires nonzero(host.append) {
 u64 i=0u64;while(i<count){u32 at=host.offset(context,i);if(at>=first){host.append(context,i,at-first);}i+=1u64;}return size-first;
}
extern "C" ExternalPositionStep external_position_step(Phase cursor,ExternalPositionFacts facts) on cpu {
 Phase c=cursor;
 if(c.phase==0){if(facts.cpu==0){return ExternalPositionStep(c,ExternalPositionNeed::BadTarget);}if(facts.explicit_type==0||facts.arguments!=1u64){return ExternalPositionStep(c,ExternalPositionNeed::BadArguments);}if(facts.explicit_type==2){return ExternalPositionStep(c,ExternalPositionNeed::Owned);}c.phase=1;return ExternalPositionStep(c,ExternalPositionNeed::Type);}
 if(c.phase==1){if(facts.owns!=0){return ExternalPositionStep(c,ExternalPositionNeed::Owned);}if(facts.views!=0||facts.empty!=0){return ExternalPositionStep(c,ExternalPositionNeed::BadLayout);}c.phase=2;return ExternalPositionStep(c,ExternalPositionNeed::Argument);}
 if(c.phase==2){if(facts.present==0){return ExternalPositionStep(c,ExternalPositionNeed::Empty);}c.phase=3;return ExternalPositionStep(c,ExternalPositionNeed::RequireAddress);}
 if(c.phase==3){c.phase=4;return ExternalPositionStep(c,ExternalPositionNeed::Borrow);}
 if(c.phase==4){c.phase=5;return ExternalPositionStep(c,ExternalPositionNeed::Requirement);}
 if(c.phase==5){c.phase=6;return ExternalPositionStep(c,ExternalPositionNeed::BorrowKind);}
 if(c.phase==6){c.phase=7;return ExternalPositionStep(c,ExternalPositionNeed::Identity);}
 if(c.phase==7){if(facts.identity!=0){c.phase=10;return ExternalPositionStep(c,ExternalPositionNeed::Reword);}c.phase=8;return ExternalPositionStep(c,ExternalPositionNeed::KnownBits);}
 if(c.phase==8){c.phase=9;return ExternalPositionStep(c,facts.constant!=0?ExternalPositionNeed::ConstantIdentity:ExternalPositionNeed::DynamicIdentity);}
 if(c.phase==9){c.phase=10;return ExternalPositionStep(c,ExternalPositionNeed::Reword);}
 if(c.phase==10){c.phase=11;return ExternalPositionStep(c,ExternalPositionNeed::Low);}
 if(c.phase==11){c.phase=12;return ExternalPositionStep(c,ExternalPositionNeed::High);}
 return ExternalPositionStep(c,facts.external!=0?ExternalPositionNeed::ReadyExternal:ExternalPositionNeed::ReadyBorrowed);
}
extern "C" u32 data_external_sources(u32 pending,address context,cfn<u32,address> next) on cpu requires nonzero(next) {
 if(pending!=0){return 0;}u32 source=next(context);if(source==0){return 0;}
 while(source!=0){if(source!=1){return 0;}source=next(context);}return 1;
}

void emit_dataset_window(address context, usize field, DatasetWriteRegion region, DatasetWriteHost host)
    on cpu requires nonzero(host.offset) requires nonzero(host.emit) {
    usize start = region.word==0 ? field : host.offset(context,field,region.word);
    host.emit(context,start,region.bytes);
}

// Each field window repeats over the same rows with the same stride.
void lower_dataset_windows(address context, usize count, DatasetWriteHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.field) requires nonzero(host.offset)
    requires nonzero(host.emit) {
    usize field=host.field(context);
    DatasetWriteRegion current=host.next(context);
    usize index=1u64;
    while (index<count) {
        DatasetWriteRegion part=host.next(context);
        u64 end=u64(current.word)+u64(current.bytes);
        u64 part_end=u64(part.word)+u64(part.bytes);
        if (u64(part.word)<=end && part_end-u64(current.word)<=4294967295u64) {
            if (part_end>end) { current.bytes=u32(part_end-u64(current.word)); }
        } else {
            emit_dataset_window(context,field,current,host);
            current=part;
        }
        index+=1u64;
    }
    emit_dataset_window(context,field,current,host);
}

extern "C" void lower_call_dataset_writes(address context, usize arguments, DatasetWriteHost host) on cpu
    requires nonzero(host.select) requires nonzero(host.next) requires nonzero(host.field)
    requires nonzero(host.offset) requires nonzero(host.emit) {
    usize argument=0u64;
    while (argument<arguments) {
        usize count=host.select(context,argument);
        if (count!=0u64) { lower_dataset_windows(context,count,host); }
        argument+=1u64;
    }
}
