module bootstrap.function_body_lifecycle;
import bootstrap.ordered_tree;

T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
extern "C" CheckedDispatch impl_checked_dispatch(SignatureNode declaration) on cpu {
    FunctionNode function = binding_node<FunctionNode>(declaration.storage.nodes,declaration.offset);
    if (function.kind == 2) { return CheckedDispatch::Constant; }
    if (function.kind == 0 && function.target == 1) { return CheckedDispatch::Native; }
    return CheckedDispatch::Body;
}
extern "C" CheckedProgramStep impl_checked_program_step(u32 phase) on cpu {
    if (phase == 0) { return CheckedProgramStep(1,CheckedProgramNeed::Program); }
    if (phase == 1) { return CheckedProgramStep(2,CheckedProgramNeed::Prefixes); }
    return CheckedProgramStep(phase,CheckedProgramNeed::Builder);
}
extern "C" void impl_checked_prefixes(SignatureNode declaration,address context,
    cfn<u32,address,PrefixPredicate,bootstrap.ast_storage::Span> bind) on cpu requires nonzero(bind) {
    address nodes = declaration.storage.nodes;
    Slice contracts = binding_node<FunctionNode>(nodes,declaration.offset).contracts;
    u64 index = 0u64;
    while (index < contracts.count) {
        ContractNode contract = binding_node<ContractNode>(nodes,binding_member(nodes,contracts,index));
        index += 1u64;
        if (contract.kind == 0) {
            match (binding_node<PredicateNode>(nodes,contract.predicate.offset)) {
                PredicateNode::Prefix(prefix) {
                    if (bind(context,prefix,contract.span) == 0) { return; }
                }
                PredicateNode::Nonzero(unused) {}
                PredicateNode::Nonempty(unused) {}
                PredicateNode::Index(unused) {}
                PredicateNode::Contiguous(unused) {}
                PredicateNode::Initialized(unused) {}
                PredicateNode::SameLength(unused) {}
                PredicateNode::Cleanup(unused) {}
                PredicateNode::Memory(unused) {}
                PredicateNode::Range(unused) {}
            }
        }
    }
}
bool checked_void_name(address name,u64 length) on cpu {
    return length == 4u64
        && u32(binding_node<u8>(name,0u64)) == 118 && u32(binding_node<u8>(name,1u64)) == 111
        && u32(binding_node<u8>(name,2u64)) == 105 && u32(binding_node<u8>(name,3u64)) == 100;
}
extern "C" CheckedBodyStep impl_checked_body_step(u32 phase,CheckedBodyFacts facts) on cpu {
    if (phase == 0) { return CheckedBodyStep(1,CheckedBodyNeed::Context); }
    if (phase == 1 && facts.application != 0) { return CheckedBodyStep(2,CheckedBodyNeed::Views); }
    if (phase == 1 || phase == 2) { return CheckedBodyStep(3,CheckedBodyNeed::Parameters); }
    if (phase == 3) { return CheckedBodyStep(4,CheckedBodyNeed::Result); }
    if (phase == 4 && !checked_void_name(facts.result_name,facts.result_length) && facts.never == 0) {
        return CheckedBodyStep(5,CheckedBodyNeed::Layout);
    }
    if (phase == 4 || phase == 5) { return CheckedBodyStep(6,CheckedBodyNeed::ReturnInputs); }
    if (phase == 6) { return CheckedBodyStep(7,CheckedBodyNeed::Body); }
    return CheckedBodyStep(phase,CheckedBodyNeed::Finish);
}
extern "C" CheckedFinishStep impl_checked_finish_step(u32 phase,usize index,u32 returned,
    usize written,u32 present) on cpu {
    if (phase == 0 && returned != 0) {
        return CheckedFinishStep(1,CheckedFinishNeed::NormalizeReturn,index);
    }
    if (phase == 2 && present != 0) {
        return CheckedFinishStep(3,CheckedFinishNeed::NormalizeWritten,index);
    }
    if (phase < 4) {
        usize next = phase >= 2 ? index+1u64 : index;
        if (next < written) { return CheckedFinishStep(2,CheckedFinishNeed::InspectWritten,next); }
        if (returned != 0) { return CheckedFinishStep(4,CheckedFinishNeed::Outputs,next); }
    }
    if (phase <= 4) { return CheckedFinishStep(5,CheckedFinishNeed::Canonical,index); }
    return CheckedFinishStep(phase,CheckedFinishNeed::Publish,index);
}
struct RecursiveArgumentRow { usize memory; address arguments; };
struct RecursiveForwardRow { usize reg; usize component; address arguments; };
struct RecursiveInheritedRow { usize reg; address domain; };
struct RecursiveForward { usize component; address arguments; };
struct RecursiveState {
    address context;
    SeekName function;
    usize exits;
    RecursiveHost host;
    OrderedTree arguments;
    OrderedTree forwarded;
    OrderedTree inherited;
};
extern "C" i32 order_recursive_argument(address key, address entry) on cpu {
    usize a = unsafe_position<usize>(key);
    usize b = unsafe_position<RecursiveArgumentRow>(entry).memory;
    return a < b ? i32(-1) : (a > b ? i32(1) : i32(0));
}
extern "C" i32 order_recursive_forward(address key, address entry) on cpu {
    usize a = unsafe_position<usize>(key);
    usize b = unsafe_position<RecursiveForwardRow>(entry).reg;
    return a < b ? i32(-1) : (a > b ? i32(1) : i32(0));
}
extern "C" i32 order_recursive_inherited(address key, address entry) on cpu {
    RecursiveInheritedRow a = unsafe_position<RecursiveInheritedRow>(key);
    RecursiveInheritedRow b = unsafe_position<RecursiveInheritedRow>(entry);
    if (a.reg != b.reg) { return a.reg < b.reg ? i32(-1) : i32(1); }
    u64 da = address_bits(a.domain);
    u64 db = address_bits(b.domain);
    return da < db ? i32(-1) : (da > db ? i32(1) : i32(0));
}
void recursive_remember_argument(address tree, usize memory, address arguments) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<RecursiveArgumentRow>();
    OrderedPlace place = ordered_tree_seek(tree, stride, address_of(memory), c_function(order_recursive_argument));
    address entry = place.entry != address() ? place.entry : ordered_tree_insert_slot(tree, stride, place.parent, place.order);
    unsafe_position<RecursiveArgumentRow>(entry) = RecursiveArgumentRow(memory, arguments);
}
address recursive_find_argument(address tree, usize memory) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<RecursiveArgumentRow>();
    OrderedPlace place = ordered_tree_seek(tree, stride, address_of(memory), c_function(order_recursive_argument));
    return place.entry != address() ? unsafe_position<RecursiveArgumentRow>(place.entry).arguments : address();
}
void recursive_remember_forward(address tree, usize reg, usize component, address arguments) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<RecursiveForwardRow>();
    OrderedPlace place = ordered_tree_seek(tree, stride, address_of(reg), c_function(order_recursive_forward));
    address entry = place.entry != address() ? place.entry : ordered_tree_insert_slot(tree, stride, place.parent, place.order);
    unsafe_position<RecursiveForwardRow>(entry) = RecursiveForwardRow(reg, component, arguments);
}
RecursiveForward recursive_find_forward(address tree, usize reg) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<RecursiveForwardRow>();
    OrderedPlace place = ordered_tree_seek(tree, stride, address_of(reg), c_function(order_recursive_forward));
    if (place.entry == address()) { return RecursiveForward(0u64, address()); }
    RecursiveForwardRow row = unsafe_position<RecursiveForwardRow>(place.entry);
    return RecursiveForward(row.component, row.arguments);
}
void recursive_remember_inherited(address tree, usize reg, address domain) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<RecursiveInheritedRow>();
    RecursiveInheritedRow key = RecursiveInheritedRow(reg, domain);
    OrderedPlace place = ordered_tree_seek(tree, stride, address_of(key), c_function(order_recursive_inherited));
    if (place.entry == address()) {
        address entry = ordered_tree_insert_slot(tree, stride, place.parent, place.order);
        unsafe_position<RecursiveInheritedRow>(entry) = key;
    }
}
extern "C" void impl_recursive_ranges(address context,SeekName function,usize models,usize exits,RecursiveHost host) on cpu
 requires nonzero(host.model) requires nonzero(host.calls)
 requires nonzero(host.exit) requires nonzero(host.reg)
 requires nonzero(host.domains) requires nonzero(host.contains_domain)
 requires nonzero(host.origin) requires nonzero(host.same_origin)
 requires nonzero(host.apply) requires nonzero(host.mark_domain) {
 OrderedTree empty_tree = OrderedTree(address(),0u64,0u64,0u64);
 RecursiveState state = RecursiveState(context,function,exits,host,empty_tree,empty_tree,empty_tree);
 usize at=0u64;bool called=false;
 while(at<models){
  RecursiveModelCall call=host.model(context,at);at+=1u64;
  if(seek_same_name(function,call.function)){
   recursive_remember_argument(address_of(state.arguments),call.memory,call.arguments);
   called=true;
  }
 }
 if(!called){return;}
 host.calls(context,address_of(state));
 usize components=0u64;bool returned=false;at=0u64;
 while(at<exits){RecursiveValue value=host.exit(context,at);at+=1u64;if(address_bits(value.node)!=0u64){components=value.count;returned=true;break;}}
 if(!returned){
  fact_tree_clear(address_of(state.arguments));
  fact_tree_clear(address_of(state.forwarded));
  return;
 }
 usize component=0u64;
 while(component<components){
  at=0u64;
  while(at<exits){
   RecursiveValue value=host.exit(context,at);at+=1u64;
   if(address_bits(value.node)!=0u64){
    RecursiveForward forward=recursive_find_forward(address_of(state.forwarded),host.reg(value.node,component));
    if(address_bits(forward.arguments)==0u64||forward.component!=component){host.domains(context,address_of(state),value.node,component);break;}
   }
  }
  component+=1u64;
 }
 host.apply(context,address_of(state));
 fact_tree_clear(address_of(state.arguments));
 fact_tree_clear(address_of(state.forwarded));
 fact_tree_clear(address_of(state.inherited));
}
extern "C" void impl_recursive_call(address state,RecursiveNativeCall call) on cpu {
 SeekName function=unsafe_position<RecursiveState>(state).function;
 if(call.defined==0||!seek_same_name(function,call.function)||call.memory_present==0){return;}
 address arguments=recursive_find_argument(address_of(unsafe_position<RecursiveState>(state).arguments),call.memory);
 if(address_bits(arguments)==0u64){return;}
 address forwarded=address_of(unsafe_position<RecursiveState>(state).forwarded);
 usize component=0u64;
 while(component<call.count){
  usize reg=unsafe_position<usize>(unsafe_address(address_bits(call.regs)+u64(component)*8u64));
  recursive_remember_forward(forwarded,reg,component,arguments);component+=1u64;
 }
}
extern "C" void impl_recursive_domain(address state,usize component,RecursiveDomain domain) on cpu {
 if(domain.kind!=1||domain.origin_kind!=1){return;}
 address context=unsafe_position<RecursiveState>(state).context;
 usize exits=unsafe_position<RecursiveState>(state).exits;
 RecursiveHost host=unsafe_position<RecursiveState>(state).host;
 address forwarded=address_of(unsafe_position<RecursiveState>(state).forwarded);
 if(host.exit==cfn<RecursiveValue,address,usize>()||host.reg==cfn<usize,address,usize>()
    ||host.contains_domain==cfn<u32,address,usize,address>()||host.origin==cfn<address,address,address,usize>()
    ||host.same_origin==cfn<u32,address,address>()){return;}
 usize at=0u64;
 while(at<exits){
  RecursiveValue value=host.exit(context,at);at+=1u64;
  if(address_bits(value.node)!=0u64){
   RecursiveForward forward=recursive_find_forward(forwarded,host.reg(value.node,component));
   if(address_bits(forward.arguments)!=0u64&&forward.component==component){
    usize index=0u64;bool preserved=false;
    while(true){
     address origin=host.origin(forward.arguments,domain.origin,index);if(address_bits(origin)==0u64){break;}
     if(host.same_origin(origin,domain.origin)!=0){preserved=true;break;}index+=1u64;
    }
    if(!preserved){return;}
   }else if(host.contains_domain(value.node,component,domain.original)==0){return;}
  }
 }
 address inherited=address_of(unsafe_position<RecursiveState>(state).inherited);
 at=0u64;
 while(at<exits){
  RecursiveValue value=host.exit(context,at);at+=1u64;
  if(address_bits(value.node)!=0u64){
   usize reg=host.reg(value.node,component);RecursiveForward forward=recursive_find_forward(forwarded,reg);
   if(address_bits(forward.arguments)!=0u64&&forward.component==component){
    recursive_remember_inherited(inherited,reg,domain.original);
   }
  }
 }
}
extern "C" void impl_recursive_apply(address state,RecursiveValue value) on cpu {
 RecursiveHost host=unsafe_position<RecursiveState>(state).host;
 if(host.reg==cfn<usize,address,usize>()||host.mark_domain==cfn<void,address,usize,address>()){return;}
 OrderedTree tree=unsafe_position<RecursiveState>(state).inherited;
 u64 stride=size_of<OrderedNode>()+size_of<RecursiveInheritedRow>();
 usize component=0u64;
 while(component<value.count){
  usize reg=host.reg(value.node,component);
  u64 current=tree.root;
  u64 best=0u64;
  while(current!=0u64){
   address node=unsafe_address(address_bits(tree.records)+(current-1u64)*stride);
   RecursiveInheritedRow row=unsafe_position<RecursiveInheritedRow>(unsafe_address(address_bits(node)+size_of<OrderedNode>()));
   OrderedNode links=unsafe_position<OrderedNode>(node);
   if(row.reg>=reg){best=current;current=links.left;}
   else{current=links.right;}
  }
  while(best!=0u64){
   address node=unsafe_address(address_bits(tree.records)+(best-1u64)*stride);
   RecursiveInheritedRow row=unsafe_position<RecursiveInheritedRow>(unsafe_address(address_bits(node)+size_of<OrderedNode>()));
   if(row.reg!=reg){break;}
   host.mark_domain(value.node,component,row.domain);
   best=ordered_tree_next(tree,stride,best);
  }
  component+=1u64;
 }
}
extern "C" Cursor impl_start() on cpu {return Cursor(0,0,0u64,0u64);}
extern "C" BeginStep impl_begin_step(Cursor state,BeginFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){
  if(facts.void_name!=0&&facts.dataset==0&&facts.tile==0&&facts.view==0){c.phase=3;return BeginStep(c,BeginNeed::Void);}
  if(facts.never!=0){c.phase=3;return BeginStep(c,BeginNeed::Never);}
  c.phase=1;
  if(facts.layout_ready==0){return BeginStep(c,BeginNeed::Type);}
 }
 if(c.phase==1){
  if(facts.owns!=0&&(facts.value_function==0||facts.cpu==0)){return BeginStep(c,BeginNeed::InvalidOwned);}
  if(facts.dataset!=0){
   c.phase=2;
   if(facts.layout_ready==0){return BeginStep(c,BeginNeed::Shape);}
  }else{
   c.phase=3;return BeginStep(c,BeginNeed::Value);
  }
 }
 if(c.phase==2){c.phase=3;return BeginStep(c,BeginNeed::Dataset);}
 if(c.phase==3){c.phase=4;return BeginStep(c,BeginNeed::Early);}
 if(c.phase==4){
  if(facts.early!=0&&facts.cooperative!=0){return BeginStep(c,BeginNeed::InvalidCooperative);}
  c.phase=5;c.index=0u64;
 }
 if(c.phase==6){c.index+=1u64;c.phase=5;}
 if(c.phase==5){
  if(facts.early!=0&&c.index<facts.scalars){c.phase=6;return BeginStep(c,BeginNeed::Slot);}
  c.phase=7;
 }
 if(c.phase==7){c.phase=8;return BeginStep(c,BeginNeed::Initial);}
 if(c.phase==8){c.phase=9;return BeginStep(c,BeginNeed::Inputs);}
 if(c.phase==9){c.phase=10;return BeginStep(c,BeginNeed::Context);}
 return BeginStep(c,BeginNeed::Complete);
}
extern "C" SequenceStep impl_sequence_step(Cursor state,u64 count,u32 possible,u32 continuing) on cpu {
 Cursor c=state;
 if(c.phase==0){c.phase=1;return SequenceStep(c,possible!=0 ? SequenceNeed::StartNext : SequenceNeed::StartStop);}
 if(c.phase==2){c.phase=3;return SequenceStep(c,SequenceNeed::After);}
 if(c.phase==3){c.index+=1u64;}
 if(c.index>=count||continuing==0){return SequenceStep(c,SequenceNeed::Complete);}
 c.phase=2;return SequenceStep(c,SequenceNeed::Statement);
}
extern "C" FinishStep impl_finish_step(Cursor state,FinishFacts facts) on cpu {
 Cursor c=state;
 if(c.phase==0){
  if(facts.expected==1&&facts.continuing!=0){return FinishStep(c,FinishNeed::InvalidNever);}
  if(facts.continuing!=0){
   if(facts.expected==2||facts.expected==3){return FinishStep(c,facts.empty!=0 ? FinishNeed::MissingEmpty : FinishNeed::MissingReturn);}
   c.phase=1;return FinishStep(c,FinishNeed::ImplicitReturn);
  }
  c.phase=1;
 }
 if(c.phase==1){c.phase=2;return FinishStep(c,FinishNeed::Context);}
 if(c.phase==2){c.phase=6;return FinishStep(c,FinishNeed::Code);}
 if(c.phase==6){c.phase=7;return FinishStep(c,FinishNeed::Initial);}
 if(c.phase==7){c.phase=8;return FinishStep(c,FinishNeed::First);}
 if(c.phase==8){
  if(facts.present==0){return FinishStep(c,FinishNeed::NoExit);}
  c.phase=9;return FinishStep(c,FinishNeed::FirstModel);
 }
 if(c.phase==9){
  c.index=0u64;
  if(facts.scoped!=0){c.phase=10;}
  else {c.phase=12;return FinishStep(c,facts.result!=0 ? FinishNeed::Registers : FinishNeed::EmptyRegisters);}
 }
 if(c.phase==11){c.index+=1u64;c.phase=10;}
 if(c.phase==10){
  if(c.index<facts.slots&&c.index<facts.scalars){c.phase=11;return FinishStep(c,FinishNeed::Slot);}
  c.phase=12;
 }
 if(c.phase==12){c.phase=13;return FinishStep(c,FinishNeed::Written);}
 if(c.phase==13){c.phase=14;return FinishStep(c,FinishNeed::BindFirst);}
 if(c.phase==14){c.phase=15;return FinishStep(c,FinishNeed::NextExit);}
 if(c.phase==15){
  if(facts.present!=0){c.phase=16;return FinishStep(c,FinishNeed::BindOther);}
  c.phase=20;
 }
 if(c.phase==16){c.phase=17;return FinishStep(c,FinishNeed::MergePath);}
 if(c.phase==17){
  c.phase=18;
  if(facts.result!=0&&facts.other_result!=0){return FinishStep(c,FinishNeed::JoinResult);}
 }
 if(c.phase==18){c.phase=14;return FinishStep(c,FinishNeed::MergeBorrowed);}
 if(c.phase==20){c.phase=21;return FinishStep(c,FinishNeed::RebindWritten);}
 if(c.phase==21){c.phase=22;return FinishStep(c,FinishNeed::Snapshot);}
 if(c.phase==22){c.phase=23;if(facts.return_consumer!=0){return FinishStep(c,FinishNeed::OutputStorage);}}
 if(c.phase==38){c.phase=23;}
 if(c.phase==23){c.phase=24;return FinishStep(c,FinishNeed::NextModel);}
 if(c.phase==24){
  if(facts.present==0){c.phase=40;}
  else {
   if(facts.model==2){c.phase=37;return FinishStep(c,FinishNeed::Dataset);}
   c.phase=25;return FinishStep(c,FinishNeed::Parameter);
  }
 }
 if(c.phase==25){c.phase=26;return FinishStep(c,FinishNeed::Place);}
 if(c.phase==26){
  c.flags=facts.declared!=0&&facts.owns==0&&facts.top!=0&&facts.cpu!=0 ? 1 : 0;
  c.phase=27;return FinishStep(c,c.flags!=0 ? FinishNeed::DirectGuards : FinishNeed::Guards);
 }
 if(c.phase==27){
  if(facts.declared!=0&&facts.owns!=0){c.phase=34;return FinishStep(c,FinishNeed::Ownership);}
  if(facts.declared!=0&&c.flags!=0){c.part=0u64;c.phase=28;}
  else {c.phase=34;}
 }
 if(c.phase==29&&facts.active!=0){c.phase=30;return FinishStep(c,FinishNeed::Initialization);}
 if(c.phase==29||c.phase==30){c.part+=1u64;c.phase=28;}
 if(c.phase==28){
  if(c.part<facts.guards){c.phase=29;return FinishStep(c,FinishNeed::Guard);}
  c.phase=34;
 }
 if(c.phase==34){
  c.phase=37;
  if(facts.model==1){return FinishStep(c,FinishNeed::Value);}
  if(facts.model==3){return FinishStep(c,FinishNeed::Owned);}
  return FinishStep(c,FinishNeed::InvalidModel);
 }
 if(c.phase==37){c.phase=38;return FinishStep(c,FinishNeed::Insert);}
 if(c.phase==40){c.phase=41;if(facts.scoped!=0&&facts.result!=0){return FinishStep(c,FinishNeed::RebindResult);}}
 if(c.phase==41){c.phase=42;if(facts.top!=0){return FinishStep(c,FinishNeed::Publish);}}
 return FinishStep(c,FinishNeed::Complete);
}
extern "C" u32 impl_written_consumer(u32 kind) on cpu {return kind!=2 ? 1 : 0;}
extern "C" u64 impl_parameter(u64 count,address context,cfn<u32,address,u64> equal) on cpu requires nonzero(equal) {
 u64 index=0u64;while(index<count){if(equal(context,index)!=0){return index;}index+=1u64;}return count;
}
extern "C" BranchStep impl_branch_step(BranchCursor cursor,BranchFacts facts) on cpu {
    BranchCursor c=cursor;
    if (c.phase==0) {
        if (facts.truth!=0) { c.phase=3;return BranchStep(c,facts.truth==2 ? BranchNeed::KnownYes : BranchNeed::KnownNo,0); }
        c.phase=1;
        return BranchStep(c,BranchNeed::DynamicYes,facts.outer_control!=0 && facts.condition_uniform!=0 ? 1 : 0);
    }
    if (c.phase==1) { c.phase=2;return BranchStep(c,BranchNeed::DynamicNo,0); }
    if (c.phase==2) {
        c.phase=3;BranchNeed need;
        if (facts.yes_live!=0 && facts.no_live==0) { need=BranchNeed::OnlyYes; }
        else if (facts.yes_live==0 && facts.no_live!=0) { need=BranchNeed::OnlyNo; }
        else if (facts.yes_live!=0 && facts.no_live!=0) { need=BranchNeed::Both; }
        else { need=BranchNeed::Neither; }
        u32 uniform=facts.outer_control!=0 && (facts.condition_uniform!=0 || (facts.yes_live!=0 && facts.no_live!=0)) ? 1 : 0;
        return BranchStep(c,need,uniform);
    }
    return BranchStep(c,BranchNeed::Complete,0);
}
extern "C" SelectionMergePlan impl_selection_merge(SelectionMergeInput input) on cpu {
 bool yes=input.yes_live!=0;bool no=input.no_live!=0;
 SelectionInitChoice remember=input.truth==2||(input.truth==0&&yes&&!no) ? SelectionInitChoice::Yes
  : (input.truth==1||(input.truth==0&&!yes&&no) ? SelectionInitChoice::No : SelectionInitChoice::None);
 u32 keep_yes=input.truth!=1 ? 1 : 0;
 u32 keep_no=input.truth!=2 ? 1 : 0;
 SelectionEffectsChoice effects=input.truth==2 ? SelectionEffectsChoice::Yes
  : (input.truth==1 ? SelectionEffectsChoice::No : SelectionEffectsChoice::Merge);
 SelectionPathChoice path=input.truth!=0
  ? (input.truth==2 ? SelectionPathChoice::Yes : SelectionPathChoice::No)
  : (yes ? (no ? SelectionPathChoice::Either : SelectionPathChoice::Yes)
         : (no ? SelectionPathChoice::No : SelectionPathChoice::Impossible));
 u32 select_exits=input.truth!=0&&input.returns!=0 ? (input.truth==2 ? 2 : 1) : 0;
 SelectionFlowChoice flow=input.truth!=0
  ? (input.truth==2 ? SelectionFlowChoice::Yes : SelectionFlowChoice::No)
  : SelectionFlowChoice::Union;
 SelectionEnvChoice env=input.truth==1 ? SelectionEnvChoice::No
  : (input.truth==0&&yes&&no ? SelectionEnvChoice::Join
     : (input.truth==0&&!yes&&no ? SelectionEnvChoice::No : SelectionEnvChoice::Yes));
 u32 restore_init=input.truth!=0||(yes!=no) ? 1 : 0;
 return SelectionMergePlan(remember,keep_yes,keep_no,effects,path,select_exits,flow,env,restore_init,input.uniform);
}
extern "C" SelectionStep impl_selection_step(SelectionCursor cursor,SelectionFacts facts) on cpu {
 SelectionCursor c=cursor;
 if(c.phase==0){c.phase=1;return SelectionStep(c,SelectionNeed::Prepare,0);}
 if(c.phase==1){c.phase=2;return SelectionStep(c,SelectionNeed::Modified,0);}
 if(c.phase==2){c.phase=3;return SelectionStep(c,SelectionNeed::EnterYes,facts.outer!=0&&facts.condition!=0 ? 1 : 0);}
 if(c.phase==3){c.phase=4;return SelectionStep(c,SelectionNeed::Yes,0);}
 if(c.phase==4){
  if(facts.continuing!=0&&facts.present==0){return SelectionStep(c,SelectionNeed::Missing,0);}
  c.phase=5;return SelectionStep(c,SelectionNeed::EnterNo,0);
 }
 if(c.phase==5){c.phase=6;return SelectionStep(c,SelectionNeed::No,0);}
 if(c.phase==6){
  if(facts.continuing!=0&&facts.present==0){return SelectionStep(c,SelectionNeed::Missing,0);}
  c.phase=7;if(facts.present!=0&&facts.other!=0){return SelectionStep(c,SelectionNeed::Same,0);}
 }
 return SelectionStep(c,SelectionNeed::Finish,0);
}
bool temporary_owner_name(OwnerName name) on cpu {
 if(name.length<10u64){return false;}u64 index=0u64;
 while(index<10u64){u64 part=index<8u64 ? 7954884667833999616u64 : 14964u64;u64 shift=(index<8u64 ? index : index-8u64)*8u64;
  if(unsafe_position<u8>(unsafe_address(address_bits(name.data)+index))!=u8(part>>shift)){return false;}index+=1u64;
 }return true;
}
extern "C" u32 impl_is_owner_candidate(OwnerName name, OwnerBinding binding) on cpu {
 return temporary_owner_name(name)&&binding.original==0&&binding.may_own!=0&&binding.reference==0 ? 1 : 0;
}
extern "C" u32 impl_retain_owner(address context,
 cfn<u32,address> append_resource, cfn<u32,address> restrict, cfn<OwnerSource,address> next_source) on cpu
 requires nonzero(append_resource) requires nonzero(restrict) requires nonzero(next_source) {
 while(append_resource(context)!=0){}
 if(restrict(context)!=0){return 1;}
 while(true){
  OwnerSource source=next_source(context);
  if(source==OwnerSource::End){return 0;}
  if(source==OwnerSource::Overlap){return 1;}
 }
}
u64 owner_ordinal(OwnerName name) on cpu {u64 index=10u64;u64 value=0u64;while(index<name.length){value=value*10u64+u64(unsafe_position<u8>(unsafe_address(address_bits(name.data)+index)))-48u64;index+=1u64;}return value;}
address owner_name_at(address names,u64 index) on cpu {return unsafe_address(address_bits(names)+index*size_of<OwnerName>());}
void swap_owner_names(address names,u64 left,u64 right) on cpu {
 address a=owner_name_at(names,left);address b=owner_name_at(names,right);
 OwnerName saved=unsafe_position<OwnerName>(a);
 unsafe_position<OwnerName>(a)=unsafe_position<OwnerName>(b);
 unsafe_position<OwnerName>(b)=saved;
}
void sift_owner_names(address names,u64 root,u64 end) on cpu {
 u64 at=root;while(at<end/2u64){u64 child=at*2u64+1u64;
  if(child+1u64<end&&owner_ordinal(unsafe_position<OwnerName>(owner_name_at(names,child)))<owner_ordinal(unsafe_position<OwnerName>(owner_name_at(names,child+1u64)))){child+=1u64;}
  if(owner_ordinal(unsafe_position<OwnerName>(owner_name_at(names,at)))>=owner_ordinal(unsafe_position<OwnerName>(owner_name_at(names,child)))){break;}
  swap_owner_names(names,at,child);at=child;
 }
}
extern "C" void impl_sort_owner_names(address names, u64 count) on cpu {
 u64 root=count/2u64;while(root>0u64){root-=1u64;sift_owner_names(names,root,count);}
 u64 end=count;while(end>1u64){end-=1u64;swap_owner_names(names,0u64,end);sift_owner_names(names,0u64,end);}
}
extern "C" LexicalStep impl_lexical_block_step(Cursor cursor,u64 count,u32 continuing) on cpu {
 Cursor c=cursor;
 if(c.phase<10){
  SequenceStep sequence=impl_sequence_step(c,count,1,continuing);c=sequence.cursor;
  if(sequence.need==SequenceNeed::StartNext||sequence.need==SequenceNeed::StartStop){return LexicalStep(c,LexicalNeed::Enter);}
  if(sequence.need==SequenceNeed::Statement){return LexicalStep(c,LexicalNeed::Statement);}
  if(sequence.need==SequenceNeed::After){return LexicalStep(c,LexicalNeed::After);}
  c.phase=10;return LexicalStep(c,LexicalNeed::Finish);
 }
 if(c.phase==10){if(continuing!=0){c.phase=11;return LexicalStep(c,LexicalNeed::Release);}c.phase=12;return LexicalStep(c,LexicalNeed::Retain);}
 if(c.phase==11){c.phase=12;return LexicalStep(c,LexicalNeed::Retain);}
 return LexicalStep(c,LexicalNeed::Complete);
}
extern "C" SourceStatementStep impl_source_statement_step(LocalCursor cursor,SignatureNode source,SourceStatementFacts facts) on cpu {
 SourceStatementStep result=SourceStatementStep(cursor,SourceStatementNeed::Complete,Text(0,bootstrap.ast_storage::Span(0u64,0u64)),Text(0,bootstrap.ast_storage::Span(0u64,0u64)),0u64,0u64,Slice(0u64,0u64),Slice(0u64,0u64),0);
 StmtNode statement=binding_node<StmtNode>(source.storage.nodes,source.offset);
 match(statement.kind){
  StmtKind::Declare(value){result.name=value.name;result.first=value.ty.offset;if(cursor.phase==0){result.cursor.phase=1;result.need=SourceStatementNeed::Bind;}else{result.need=SourceStatementNeed::Declare;}}
  StmtKind::Let(value){result.name=value.name;result.first=value.annotation.value.offset;result.second=value.value.offset;
   if(cursor.phase==0&&value.annotation.present!=0){result.cursor.phase=1;result.need=SourceStatementNeed::Bind;}else{result.need=SourceStatementNeed::Let;}
  }
  StmtKind::Assign(value){result.need=SourceStatementNeed::Assign;result.operation=value.operation;result.first=value.target.offset;result.second=value.value.offset;}
  StmtKind::Expr(value){result.need=SourceStatementNeed::Expression;result.first=value.offset;}
  StmtKind::If(value){result.first=value.condition.offset;result.body=value.yes;result.other=value.no;
   if(cursor.phase==0){result.cursor.phase=1;result.need=SourceStatementNeed::Condition;}
   else if(cursor.phase==1){if(facts.present!=0){result.cursor.phase=2;result.need=SourceStatementNeed::RequireBool;}}
   else{result.need=SourceStatementNeed::Conditional;}
  }
  StmtKind::While(value){result.first=value.condition.offset;result.body=value.body;if(cursor.phase==0){result.cursor.phase=1;result.need=SourceStatementNeed::InitialLoop;}else{result.need=SourceStatementNeed::While;}}
  StmtKind::For(value){result.need=SourceStatementNeed::For;result.name=value.name;result.first=value.start.offset;result.second=value.end.value.offset;result.present=value.end.present;result.body=value.body;}
  StmtKind::Break(){result.need=SourceStatementNeed::LoopControl;}
  StmtKind::Continue(){result.need=SourceStatementNeed::LoopControl;}
  StmtKind::Match(value){result.need=SourceStatementNeed::Match;result.first=value.value.offset;result.body=value.arms;}
  StmtKind::Return(value){result.need=SourceStatementNeed::Return;result.first=value.value.offset;result.present=value.present;}
  StmtKind::Parallel(value){result.need=SourceStatementNeed::Parallel;result.name=value.name;result.first=value.domain.offset;result.body=value.body;}
  StmtKind::Phase(){if(cursor.phase==0){result.cursor.phase=1;result.need=SourceStatementNeed::Entry;}else if(facts.entry==0){result.need=SourceStatementNeed::BadPhase;}}
  StmtKind::Seek(value){result.need=SourceStatementNeed::Seek;result.name=value.name;result.first=value.value.offset;}
 }
 return result;
}
StageAppendRow stage_append_row(address records, u64 stride, u64 index) on cpu {
    return unsafe_position<StageAppendRow>(unsafe_address(address_bits(records) + index * stride + size_of<OrderedNode>()));
}
StageReadRow stage_read_row(address reads, usize index) on cpu {
    return unsafe_position<StageReadRow>(unsafe_address(address_bits(reads) + index * size_of<StageReadRow>()));
}
StageWriteRow stage_write_row(address writes, usize index) on cpu {
    return unsafe_position<StageWriteRow>(unsafe_address(address_bits(writes) + index * size_of<StageWriteRow>()));
}
extern "C" void impl_stage_appends_insert(inout StageAppends store, usize output, usize counter, u32 word) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<StageAppendRow>();
    u64 current = store.root;
    u64 parent = 0u64;
    i32 order = i32(0);
    while (current != 0u64) {
        address node = ordered_tree_row(store.records, stride, current);
        address payload = unsafe_address(address_bits(node) + size_of<OrderedNode>());
        StageAppendRow row = unsafe_position<StageAppendRow>(payload);
        if (output == row.output) {
            unsafe_position<StageAppendRow>(payload) = StageAppendRow(output, counter, word);
            return;
        }
        parent = current;
        OrderedNode links = unsafe_position<OrderedNode>(node);
        if (output < row.output) {
            order = i32(-1);
            current = links.left;
        } else {
            order = i32(1);
            current = links.right;
        }
    }
    address slot = ordered_tree_insert_slot(address_of(store), stride, parent, order);
    unsafe_position<StageAppendRow>(slot) = StageAppendRow(output, counter, word);
}
extern "C" void impl_stage_appends_drop(inout StageAppends store) on cpu {
    fact_tree_clear(address_of(store));
}
extern "C" u32 impl_stage_appends_contains(read StageAppends store, usize binding) on cpu {
    u64 stride = size_of<OrderedNode>() + size_of<StageAppendRow>();
    u64 index = 0u64;
    while (index < store.count) {
        StageAppendRow row = stage_append_row(store.records, stride, index);
        if (row.output == binding || row.counter == binding) { return 1; }
        index += 1u64;
    }
    return 0;
}
extern "C" u32 impl_stage_appends_admission(u32 views, u32 overlaps, usize target, usize counter, u32 word, read StageAppends store) on cpu {
    if (views != 0) { return 1; }
    if (overlaps != 0) { return 2; }
    u64 stride = size_of<OrderedNode>() + size_of<StageAppendRow>();
    u64 index = 0u64;
    while (index < store.count) {
        StageAppendRow item = stage_append_row(store.records, stride, index);
        if ((item.output == target || item.counter == counter)
            && (item.output != target || item.counter != counter || item.word != word)) {
            return 3;
        }
        index += 1u64;
    }
    return 0;
}
extern "C" void impl_stage_appends_copy(read StageAppends store, address out) on cpu {
    OrderedTree tree = OrderedTree(store.records, store.root, store.count, store.capacity);
    u64 stride = size_of<OrderedNode>() + size_of<StageAppendRow>();
    u64 current = ordered_tree_first(tree, stride);
    u64 written = 0u64;
    while (current != 0u64) {
        StageAppendRow row = stage_append_row(store.records, stride, current - 1u64);
        unsafe_position<StageAppendRow>(unsafe_address(address_bits(out) + written * size_of<StageAppendRow>())) = row;
        written += 1u64;
        current = ordered_tree_next(tree, stride, current);
    }
}
bool stage_reads_contain(address reads, usize read_count, usize binding) on cpu {
    usize low = 0u64;
    usize high = read_count;
    while (low < high) {
        usize mid = low + (high - low) / 2u64;
        usize current = stage_read_row(reads, mid).binding;
        if (current == binding) { return true; }
        if (current < binding) { low = mid + 1u64; } else { high = mid; }
    }
    return false;
}
StageParallelAccessResult earliest_stage_append_read(address reads, usize read_count,
    StageParallelAccessResult earliest, usize binding) on cpu {
    if ((earliest.issue == StageParallelAccessIssue::Clear || binding < earliest.binding)
        && stage_reads_contain(reads, read_count, binding)) {
        return StageParallelAccessResult(StageParallelAccessIssue::AppendRead, binding);
    }
    return earliest;
}
extern "C" StageParallelAccessResult impl_stage_parallel_access(read StageAppends store,
    address reads, usize read_count, address writes, usize write_count) on cpu {
    StageParallelAccessResult append_read = StageParallelAccessResult(StageParallelAccessIssue::Clear, 0u64);
    u64 stride = size_of<OrderedNode>() + size_of<StageAppendRow>();
    u64 index = 0u64;
    while (index < store.count) {
        StageAppendRow row = stage_append_row(store.records, stride, index);
        append_read = earliest_stage_append_read(reads, read_count, append_read, row.output);
        append_read = earliest_stage_append_read(reads, read_count, append_read, row.counter);
        index += 1u64;
    }
    usize r = 0u64;
    usize w = 0u64;
    while (r < read_count) {
        usize binding = stage_read_row(reads, r).binding;
        usize r_end = r + 1u64;
        while (r_end < read_count && stage_read_row(reads, r_end).binding == binding) { r_end += 1u64; }
        if (append_read.issue == StageParallelAccessIssue::AppendRead && binding == append_read.binding) {
            return append_read;
        }
        while (w < write_count && stage_write_row(writes, w).binding < binding) { w += 1u64; }
        usize w_end = w;
        while (w_end < write_count && stage_write_row(writes, w_end).binding == binding) { w_end += 1u64; }
        usize ri = r;
        usize wi = w;
        while (ri < r_end && wi < w_end) {
            StageReadRow input = stage_read_row(reads, ri);
            StageWriteRow output = stage_write_row(writes, wi);
            if (input.cross == 0 || input.start >= input.end) {
                ri += 1u64;
            } else if (output.start >= output.end || output.end <= input.start) {
                wi += 1u64;
            } else if (output.start < input.end) {
                return StageParallelAccessResult(StageParallelAccessIssue::CrossWrite, binding);
            } else {
                ri += 1u64;
            }
        }
        r = r_end;
        w = w_end;
    }
    return StageParallelAccessResult(StageParallelAccessIssue::Clear, 0u64);
}
extern "C" StageOutputMode impl_stage_output_mode(u32 access, u32 prefix, u32 selection, read StageAppends appends, usize binding) on cpu {
    if (access == 4) { return StageOutputMode::Atomic; }
    if (prefix != 0 || selection != 0 || impl_stage_appends_contains(appends, binding) != 0) { return StageOutputMode::None; }
    return StageOutputMode::Element;
}
extern "C" void impl_stage_atomic_output(address writes, usize write_count, address ranges, usize range_count,
    address context, cfn<void,address,StageAtomicAction,u64,inout<address>> apply) on cpu requires nonzero(apply) {
    u64 part = 0u64;
    while (part < range_count) {
        StageRange r = unsafe_position<StageRange>(unsafe_address(address_bits(ranges) + part * size_of<StageRange>()));
        u64 end = u64(r.offset) + u64(r.bytes);
        address proof = address();
        apply(context, StageAtomicAction::Begin, part, proof);
        usize w = 0u64;
        while (w < write_count) {
            StageWriteProofRow row = unsafe_position<StageWriteProofRow>(unsafe_address(address_bits(writes) + w * size_of<StageWriteProofRow>()));
            if (u64(r.offset) < u64(row.end) && u64(row.start) < end) {
                proof = row.proof;
                if (row.start == r.offset && u64(row.end) == end && proof != address()) { apply(context, StageAtomicAction::Join, part, proof); }
                else { apply(context, StageAtomicAction::Forget, part, proof); }
            }
            w += 1u64;
        }
        proof = address();
        apply(context, StageAtomicAction::Assign, part, proof);
        part += 1u64;
    }
}
extern "C" usize impl_stage_element_output(address items, usize count, usize binding, usize expected_index) on cpu {
    usize i = 0u64;
    while (i < count) {
        StageElementCandidate item = unsafe_position<StageElementCandidate>(unsafe_address(address_bits(items) + i * size_of<StageElementCandidate>()));
        if (item.present != 0 && item.binding == binding && item.index == expected_index && item.same_type != 0) { return i; }
        i += 1u64;
    }
    return count;
}
