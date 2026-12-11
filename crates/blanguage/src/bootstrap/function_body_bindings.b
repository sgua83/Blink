module bootstrap.function_body_bindings;
import bootstrap.names;
import bootstrap.ordered_tree;

bool local_spelling<const N:u32>(address bytes,u64 length,read array<u8,N> expected) on cpu {
 if(length!=u64(N)){return false;}for(i in 0..N){if(unsafe_position<u8>(unsafe_address(address_bits(bytes)+u64(i)))!=expected[i]){return false;}}return true;
}
T binding_node<T>(address nodes,u64 offset) on cpu {return unsafe_position<T>(binding_at(nodes,offset));}
extern "C" u32 impl_local_publish(address bytes,u64 length) on cpu {if(local_spelling(bytes,length,"tile_publish")){return 1;}if(local_spelling(bytes,length,"tile_atomic")){return 2;}return 0;}
extern "C" LetStep impl_let_step(LocalCursor cursor,LetFacts facts) on cpu {
 LocalCursor c=cursor;
 if(c.phase==0){if(facts.collision!=0){return LetStep(c,LetNeed::Collision,0);}c.phase=1;return LetStep(c,LetNeed::Inspect,0);}
 if(c.phase==1){if(facts.publish!=0){return LetStep(c,LetNeed::Publish,facts.publish==2 ? 1 : 0);}c.phase=2;if(facts.annotation!=0){return LetStep(c,LetNeed::Expected,0);}}
 if(c.phase==2){c.phase=4;if(facts.kind==2){return LetStep(c,LetNeed::Cooperate,0);}if(facts.kind==1){c.phase=3;return LetStep(c,LetNeed::Collective,0);}return LetStep(c,LetNeed::Evaluate,0);}
 if(c.phase==3){c.phase=4;return LetStep(c,facts.tile!=0 ? LetNeed::Tile : LetNeed::Evaluate,0);}
 if(c.phase==4){if(facts.continuing==0){return LetStep(c,LetNeed::Complete,0);}if(facts.present==0){return LetStep(c,LetNeed::Missing,0);}c.phase=5;if(facts.annotation!=0){return LetStep(c,LetNeed::CheckType,0);}}
 return LetStep(c,LetNeed::Bind,0);
}
extern "C" DeclareStep impl_declare_step(LocalCursor cursor,DeclareFacts facts) on cpu {
 LocalCursor c=cursor;if(c.phase==0){if(facts.collision!=0){return DeclareStep(c,DeclareNeed::Collision);}if(facts.dataset!=0){return DeclareStep(c,DeclareNeed::Dataset);}c.phase=1;return DeclareStep(c,DeclareNeed::Type);}return DeclareStep(c,facts.owns!=0 ? DeclareNeed::Owned : DeclareNeed::Plain);
}
extern "C" ValueStep impl_value_step(ValueCursor cursor,ValueFacts facts) on cpu {
 ValueCursor c=cursor;u32 uniform=facts.uniform!=0&&facts.control!=0 ? 1 : 0;
 if(c.phase==0){c.phase=1;return ValueStep(c,ValueNeed::View,0,0u64);}
 if(c.phase==1){if(facts.collision!=0){return ValueStep(c,ValueNeed::Collision,0,0u64);}c.phase=2;return ValueStep(c,ValueNeed::Mutability,0,0u64);}
 if(c.phase==2){if(facts.mutable!=0){c.phase=6;return ValueStep(c,ValueNeed::Slots,0,0u64);}c.phase=3;return ValueStep(c,ValueNeed::ReadOnly,0,0u64);}
 if(c.phase==3){if(facts.readonly==0){return ValueStep(c,ValueNeed::Immutable,uniform,0u64);}c.phase=4;return ValueStep(c,ValueNeed::MaterializeReadOnly,0,0u64);}
 if(c.phase==4){return ValueStep(c,ValueNeed::BindReadOnly,uniform,0u64);}
 if(c.index<facts.slots&&c.index<facts.regs){u64 at=c.index;c.index+=1u64;return ValueStep(c,ValueNeed::Store,0,at);}return ValueStep(c,ValueNeed::Finish,uniform,0u64);
}
extern "C" OwnedStep impl_owned_step(LocalCursor cursor,OwnedFacts facts) on cpu {
 LocalCursor c=cursor;if(c.phase==0){if(facts.collision!=0){return OwnedStep(c,OwnedNeed::Collision,0);}c.phase=1;return OwnedStep(c,OwnedNeed::Rebound,0);}if(c.phase==1){if(facts.rebound!=0){return OwnedStep(c,OwnedNeed::Bind,1);}c.phase=2;return OwnedStep(c,OwnedNeed::Variants,0);}return OwnedStep(c,OwnedNeed::Bind,facts.variants==0 ? 1 : 0);
}
extern "C" ReturnedStep impl_returned_step(LocalCursor cursor,ReturnedFacts facts) on cpu {
 LocalCursor c=cursor;if(c.phase==0){if(facts.kind==0){return ReturnedStep(c,ReturnedNeed::Value,0);}if(facts.kind==1){return ReturnedStep(c,ReturnedNeed::Owned,0);}if(facts.kind==3){return ReturnedStep(c,ReturnedNeed::Unit,0);}c.phase=1;return ReturnedStep(c,ReturnedNeed::Name,0);}if(c.phase==1){if(facts.collision!=0){return ReturnedStep(c,ReturnedNeed::Collision,0);}c.phase=2;return ReturnedStep(c,ReturnedNeed::Rebound,0);}return ReturnedStep(c,ReturnedNeed::Dataset,facts.rebound!=0 ? 1 : 0);
}
bool binding_root(address nodes,address source,address stored,ExprRef reference,address name,u64 length) on cpu {
 ExprNode expression=binding_node<ExprNode>(nodes,reference.offset);
 match(expression.kind){ExprKind::Name(value){return binding_name(source,stored,value,name,length);}ExprKind::Member(value){return binding_root(nodes,source,stored,value.base,name,length);}ExprKind::Number(unused){return false;}ExprKind::StaticU32(unused){return false;}ExprKind::Bool(unused){return false;}ExprKind::Index(unused){return false;}ExprKind::Call(unused){return false;}ExprKind::Invoke(unused){return false;}ExprKind::Construct(unused){return false;}ExprKind::Specialize(unused){return false;}ExprKind::FunctionRef(unused){return false;}ExprKind::Cooperate(unused){return false;}ExprKind::Target(unused){return false;}ExprKind::Unary(unused){return false;}ExprKind::Binary(unused){return false;}ExprKind::Select(unused){return false;}}
}
bool rebound_body(address nodes,address source,address stored,Slice body,address name,u64 length) on cpu {
 u64 i=0u64;while(i<body.count){StmtNode statement=binding_node<StmtNode>(nodes,binding_member(nodes,body,i));
  match(statement.kind){
   StmtKind::Assign(value){if(binding_root(nodes,source,stored,value.target,name,length)){return true;}}
   StmtKind::If(value){if(rebound_body(nodes,source,stored,value.yes,name,length)||rebound_body(nodes,source,stored,value.no,name,length)){return true;}}
   StmtKind::Match(value){u64 arm=0u64;while(arm<value.arms.count){ArmNode item=binding_node<ArmNode>(nodes,binding_member(nodes,value.arms,arm));if(rebound_body(nodes,source,stored,item.body,name,length)){return true;}arm+=1u64;}}
   StmtKind::For(value){if(rebound_body(nodes,source,stored,value.body,name,length)){return true;}}
   StmtKind::While(value){if(rebound_body(nodes,source,stored,value.body,name,length)){return true;}}
   StmtKind::Declare(unused){}   StmtKind::Let(unused){}   StmtKind::Expr(unused){}   StmtKind::Parallel(unused){}   StmtKind::Return(unused){}   StmtKind::Break(){}   StmtKind::Continue(){}   StmtKind::Phase(){}   StmtKind::Seek(unused){}
  }i+=1u64;
 }return false;
}
extern "C" u32 impl_binding_rebound(address nodes,address source,address stored,Slice body,address name,u64 length) on cpu {return rebound_body(nodes,source,stored,body,name,length) ? 1 : 0;}
struct CaptureName {
    NameBytes spelling;
    NameBytes previous_binding;
    Text source;
    bool bound;
    bool captured;
};
struct CaptureNames {
    OrderedTree tree;
    NameBytes active;
};
u64 capture_name_stride() on cpu { return size_of<OrderedNode>() + size_of<CaptureName>(); }
extern "C" i32 order_capture_name(address key, address entry) on cpu {
    return compare_name(unsafe_position<NameBytes>(key), unsafe_position<CaptureName>(entry).spelling);
}
address capture_name(read SignatureNode source, inout CaptureNames names, Text text) on cpu {
    let bytes = binding_at(text.kind == 0 ? source.storage.source : source.storage.text, text.range.start);
    let spelling = NameBytes(bytes, text.range.end - text.range.start);
    let stride = capture_name_stride();
    let tree = address_of(names.tree);
    let place = ordered_tree_seek(tree, stride, address_of(spelling), c_function(order_capture_name));
    if (place.entry != address()) { return place.entry; }
    let entry = ordered_tree_insert_slot(tree, stride, place.parent, place.order);
    unsafe_position<CaptureName>(entry) = CaptureName(spelling, NameBytes(address(), 0u64), text, false, false);
    return entry;
}
void bind_capture(read SignatureNode source, inout CaptureNames names, Text text) on cpu {
    let entry = capture_name(source, names, text);
    if (!unsafe_position<CaptureName>(entry).bound) {
        unsafe_position<CaptureName>(entry).previous_binding = names.active;
        unsafe_position<CaptureName>(entry).bound = true;
        names.active = unsafe_position<CaptureName>(entry).spelling;
    }
}
void capture_reference(read SignatureNode source, inout CaptureNames names, Text text) on cpu {
    let entry = capture_name(source, names, text);
    if (!unsafe_position<CaptureName>(entry).bound && !unsafe_position<CaptureName>(entry).captured) {
        unsafe_position<CaptureName>(entry).source = text;
        unsafe_position<CaptureName>(entry).captured = true;
    }
}
void restore_capture(inout CaptureNames names, NameBytes mark) on cpu {
    let stride = capture_name_stride();
    let tree = address_of(names.tree);
    // Borrow spellings from the source image so tree growth cannot invalidate the binding chain.
    while (names.active.bytes != mark.bytes || names.active.length != mark.length) {
        let active = names.active;
        let place = ordered_tree_seek(tree, stride, address_of(active), c_function(order_capture_name));
        names.active = unsafe_position<CaptureName>(place.entry).previous_binding;
        unsafe_position<CaptureName>(place.entry).bound = false;
    }
}
void capture_expressions(read SignatureNode source,Slice list,inout CaptureNames names) on cpu {
    u64 index=0u64;
    while(index<list.count){
        capture_expression(source,binding_member(source.storage.nodes,list,index),names);
        index+=1u64;
    }
}
void capture_expression(read SignatureNode source,u64 offset,inout CaptureNames names) on cpu {
    let expression=binding_node<ExprNode>(source.storage.nodes,offset);
    match(expression.kind){
        ExprKind::Name(name){capture_reference(source,names,name);}
        ExprKind::Call(value){
            capture_reference(source,names,value.name);
            capture_expressions(source,value.arguments,names);
        }
        ExprKind::Invoke(value){
            capture_expression(source,value.callee.offset,names);
            capture_expressions(source,value.arguments,names);
        }
        ExprKind::Construct(value){capture_expressions(source,value.arguments,names);}
        ExprKind::Specialize(value){capture_expressions(source,value.arguments,names);}
        ExprKind::Cooperate(value){capture_expressions(source,value.arguments,names);}
        ExprKind::Member(value){capture_expression(source,value.base.offset,names);}
        ExprKind::Target(value){capture_expression(source,value.value.offset,names);}
        ExprKind::Unary(value){capture_expression(source,value.value.offset,names);}
        ExprKind::Index(value){
            capture_expression(source,value.base.offset,names);
            capture_expression(source,value.index.offset,names);
        }
        ExprKind::Binary(value){
            capture_expression(source,value.left.offset,names);
            capture_expression(source,value.right.offset,names);
        }
        ExprKind::Select(value){
            capture_expression(source,value.condition.offset,names);
            capture_expression(source,value.yes.offset,names);
            capture_expression(source,value.no.offset,names);
        }
        ExprKind::Number(unused){}
        ExprKind::StaticU32(unused){}
        ExprKind::Bool(unused){}
        ExprKind::FunctionRef(unused){}
    }
}
void capture_body(read SignatureNode source, Slice body, NameBytes mark, inout CaptureNames names) on cpu {
    u64 index = 0u64;
    while (index < body.count) {
        capture_statement(source, binding_member(source.storage.nodes, body, index), names);
        index += 1u64;
    }
    restore_capture(names, mark);
}
void capture_statement(read SignatureNode source, u64 offset, inout CaptureNames names) on cpu {
    let statement = binding_node<StmtNode>(source.storage.nodes, offset);
    let mark = names.active;
    match(statement.kind){
        StmtKind::Parallel(value){
            let domain=binding_node<ParallelNode>(source.storage.nodes,value.domain.offset);
            capture_reference(source,names,domain.dataset);
            if(domain.count.present!=0){capture_expression(source,domain.count.value.offset,names);}
            if(domain.selection.present!=0){capture_expression(source,domain.selection.value.offset,names);}
            bind_capture(source, names, value.name);
            capture_body(source,value.body,mark,names);
        }
        StmtKind::Let(value){
            capture_expression(source,value.value.offset,names);
            bind_capture(source, names, value.name);
        }
        StmtKind::Declare(value){bind_capture(source, names, value.name);}
        StmtKind::Expr(value){capture_expression(source,value.offset,names);}
        StmtKind::Return(value){
            if(value.present!=0){capture_expression(source,value.value.offset,names);}
        }
        StmtKind::Seek(value){capture_expression(source,value.value.offset,names);}
        StmtKind::Assign(value){
            capture_expression(source,value.target.offset,names);
            capture_expression(source,value.value.offset,names);
        }
        StmtKind::If(value){
            capture_expression(source,value.condition.offset,names);
            capture_body(source,value.yes,mark,names);
            capture_body(source,value.no,mark,names);
        }
        StmtKind::Match(value){
            capture_expression(source,value.value.offset,names);
            u64 index=0u64;
            while(index<value.arms.count){
                let arm=binding_node<ArmNode>(source.storage.nodes,binding_member(source.storage.nodes,value.arms,index));
                if (arm.binding.present != 0) { bind_capture(source, names, arm.binding.value); }
                capture_body(source, arm.body, mark, names);
                index+=1u64;
            }
        }
        StmtKind::While(value){
            capture_expression(source,value.condition.offset,names);
            capture_body(source,value.body,mark,names);
        }
        StmtKind::For(value){
            capture_expression(source,value.start.offset,names);
            if(value.end.present!=0){capture_expression(source,value.end.value.offset,names);}
            bind_capture(source, names, value.name);
            capture_body(source,value.body,mark,names);
        }
        StmtKind::Break(){}
        StmtKind::Continue(){}
        StmtKind::Phase(){}
    }
}
extern "C" void impl_application_captures(SignatureNode statement, address context,
    cfn<void,address,Text> emit) on cpu requires nonzero(emit) {
    CaptureNames names = CaptureNames(OrderedTree(address(), 0u64, 0u64, 0u64), NameBytes(address(), 0u64));
    capture_statement(statement, statement.offset, names);
    let stride = capture_name_stride();
    let tree = address_of(names.tree);
    FactCursor cursor = ordered_tree_cursor(tree, stride);
    address entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
    while (entry != address()) {
        let name = unsafe_position<CaptureName>(entry);
        if (name.captured) { emit(context, name.source); }
        entry = ordered_tree_step(tree, stride, address_of(cursor), 0);
    }
    fact_tree_clear(tree);
}
extern "C" AssignmentStep impl_assignment_step(AssignmentCursor cursor,AssignmentFacts facts) on cpu {
 AssignmentCursor c=cursor;
 if(c.phase==0){c.compound=facts.operation.length!=1u64||unsafe_position<u8>(facts.operation.data)!=61 ? 1 : 0;c.phase=1;return AssignmentStep(c,AssignmentNeed::Type);}
 if(c.phase==1){if(facts.owns!=0){c.phase=2;return AssignmentStep(c,AssignmentNeed::Projection);}c.phase=10;return AssignmentStep(c,AssignmentNeed::Name);}
 if(c.phase==2){c.phase=3;return AssignmentStep(c,AssignmentNeed::Inspect);}
 if(c.phase==3){if(facts.kind==1){c.phase=4;return AssignmentStep(c,AssignmentNeed::BaseType);}if(facts.kind==2){c.phase=2;return AssignmentStep(c,AssignmentNeed::Project);}c.phase=10;return AssignmentStep(c,AssignmentNeed::Name);}
 if(c.phase==4){if(facts.dataset!=0){c.phase=5;return AssignmentStep(c,AssignmentNeed::ElementType);}c.phase=2;return AssignmentStep(c,AssignmentNeed::Project);}
 if(c.phase==5){if(facts.owns!=0){c.phase=6;return AssignmentStep(c,AssignmentNeed::Reference);}c.phase=2;return AssignmentStep(c,AssignmentNeed::Project);}
 if(c.phase==6){if(facts.present==0){return AssignmentStep(c,AssignmentNeed::Complete);}c.phase=7;return AssignmentStep(c,AssignmentNeed::Reverse);}
 if(c.phase==7){return AssignmentStep(c,AssignmentNeed::Element);}
 if(c.phase==10){if(facts.name!=0){c.phase=11;return AssignmentStep(c,AssignmentNeed::NamedData);}c.phase=12;return AssignmentStep(c,AssignmentNeed::Place);}
 if(c.phase==11){if(facts.present!=0){return AssignmentStep(c,AssignmentNeed::Application);}c.phase=12;return AssignmentStep(c,AssignmentNeed::Place);}
 if(c.phase==12){if(facts.present==0){return AssignmentStep(c,AssignmentNeed::Complete);}c.phase=13;return AssignmentStep(c,AssignmentNeed::PlaceType);}
 if(c.phase==13){if(facts.owns!=0){return AssignmentStep(c,AssignmentNeed::Owned);}c.phase=14;return AssignmentStep(c,AssignmentNeed::BorrowKind);}
 if(c.phase==14){if(facts.borrowed!=0){c.phase=15;return AssignmentStep(c,AssignmentNeed::Hold);}c.phase=16;return AssignmentStep(c,AssignmentNeed::Right);}
 if(c.phase==15){c.phase=16;return AssignmentStep(c,AssignmentNeed::Right);}
 if(c.phase==16){if(facts.present==0){return AssignmentStep(c,AssignmentNeed::Complete);}c.phase=17;if(facts.borrowed!=0){return AssignmentStep(c,AssignmentNeed::Release);}}
 if(c.phase==17){if(c.compound!=0){c.phase=18;return AssignmentStep(c,AssignmentNeed::Read);}return AssignmentStep(c,AssignmentNeed::Write);}
 if(c.phase==18){c.phase=19;return AssignmentStep(c,AssignmentNeed::Combine);}
 return AssignmentStep(c,AssignmentNeed::Write);
}
extern "C" void impl_reverse_projection(address data,u64 count,u64 stride) on cpu {
 u64 left=0u64;
 while(left<count/2u64) {
  u64 right=count-1u64-left;
  u64 left_base=address_bits(data)+left*stride;
  u64 right_base=address_bits(data)+right*stride;
  u64 offset=0u64;
  while(offset<stride) {
   address a=unsafe_address(left_base+offset);
   address b=unsafe_address(right_base+offset);
   u8 value=unsafe_position<u8>(a);
   unsafe_position<u8>(a)=unsafe_position<u8>(b);
   unsafe_position<u8>(b)=value;
   offset+=1u64;
  }
  left+=1u64;
 }
}
extern "C" StatementBuiltin impl_statement_builtin(address bytes,u64 length) on cpu {
 if(local_spelling(bytes,length,"tile_barrier")){return StatementBuiltin::TileBarrier;}
 if(local_spelling(bytes,length,"texture_store")){return StatementBuiltin::TextureStore;}
 return StatementBuiltin::None;
}
extern "C" ExpressionStep impl_expression_step(LocalCursor cursor,ExpressionFacts facts) on cpu {
 LocalCursor c=cursor;if(c.phase==0){c.phase=1;return ExpressionStep(c,ExpressionNeed::Inspect);}
 if(c.phase==1){if(facts.kind==1){c.phase=2;return ExpressionStep(c,ExpressionNeed::AtomicQuery);}if(facts.kind==2){return ExpressionStep(c,ExpressionNeed::Cooperate);}c.phase=4;return ExpressionStep(c,ExpressionNeed::Evaluate);}
 if(c.phase==2){if(facts.atomic!=0){return ExpressionStep(c,ExpressionNeed::Atomic);}c.phase=3;return ExpressionStep(c,ExpressionNeed::BuiltinQuery);}
 if(c.phase==3){
  if(facts.builtin==StatementBuiltin::TileBarrier){return ExpressionStep(c,ExpressionNeed::Barrier);}
  if(facts.builtin==StatementBuiltin::TextureStore){return ExpressionStep(c,ExpressionNeed::TextureStore);}
  c.phase=4;return ExpressionStep(c,ExpressionNeed::Evaluate);
 }
 return ExpressionStep(c,facts.present!=0 ? ExpressionNeed::Drop : ExpressionNeed::Complete);
}
