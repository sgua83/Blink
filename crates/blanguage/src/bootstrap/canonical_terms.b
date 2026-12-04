module bootstrap.canonical_terms;
import bootstrap.clause_storage;
import bootstrap.condition_index;
import bootstrap.fact_key;
import bootstrap.numeric_bounds;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import codec.builtin_type;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 size) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address records,u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address records) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct Term {
    OrderedNode links;
    OrderedTree facts;
};

OrderedTree empty_tree() on cpu { return OrderedTree(address(),0u64,0u64,0u64); }

void clear_terms(address terms) on cpu {
    FactCursor cursor=ordered_tree_cursor(terms,size_of<Term>());
    while(cursor.front!=0u64) {
        fact_tree_clear(ordered_tree_step(terms,size_of<Term>(),address_of(cursor),0));
    }
    fact_tree_clear(terms);
}

FactView opposite_fact(address input,address unsigned32) on cpu {
    let fact=inspect_fact(input);
    let order=fact.kind==FactKind::NotEqual ? order_identity(fact.first,fact.second) : i32(0);
    return complement_fact(fact,unsigned32,order);
}

bool overlaps_term(address left,address right) on cpu {
    if(fact_tree_compare(left,right)==0 || contradictory_facts(left)!=0) { return false; }
    if(contradictory_facts(right)!=0) { return true; }
    OrderedTree work=empty_tree();
    let scratch=address_of(work);
    address active=left;
    FactCursor cursor=fact_tree_cursor(right);
    u8 unsigned32=u8(u32(BuiltinScalar::U32));
    bool possible=false;
    FactKey key;
    let raw=unsafe_address(address_bits(address_of(key)));
    while(cursor.front!=0u64) {
        let source=fact_tree_next(right,address_of(cursor),0);
        let opposite=opposite_fact(source,address_of(unsigned32));
        if(opposite.present==0) { continue; }
        materialize_fact(opposite,raw);
        if(fact_tree_contains(active,raw)!=0) { possible=true; break; }
        if(active==left) { fact_tree_copy(left,scratch); active=scratch; }
        fact_tree_insert(scratch,raw);
        if(contradictory_facts(scratch)==0) { possible=true; break; }
        fact_tree_remove(scratch,raw);
        if(cursor.front==0u64) { break; }
        if(fact_tree_insert(scratch,source)!=0 && contradictory_facts(scratch)!=0) { break; }
    }
    fact_tree_clear(scratch);
    return possible;
}

extern "C" u32 retain_term(address candidate,address old) on cpu {
    if(fact_tree_relation(candidate,old,1)!=0 || !overlaps_term(old,candidate)) {
        fact_tree_clear(old);
        return 0;
    }
    return 1;
}

extern "C" void clone_term(address source,address output) on cpu {
    unsafe_position<OrderedTree>(output)=empty_tree();
    fact_tree_copy(source,output);
}

extern "C" void clone_tree_term(address context,address source,address output) on cpu {
    clone_term(source,output);
}

bool add_term(address terms,address candidate,bool borrowed) on cpu {
    let stride=size_of<Term>();
    FactCursor cursor=ordered_tree_cursor(terms,stride);
    while(cursor.front!=0u64) {
        let old=ordered_tree_step(terms,stride,address_of(cursor),0);
        if(fact_tree_relation(old,candidate,1)!=0) {
            if(!borrowed) { fact_tree_clear(candidate); }
            return false;
        }
    }
    if(unsafe_position<OrderedTree>(terms).count!=0u64) {
        cursor=ordered_tree_cursor(terms,stride);
        while(cursor.front!=0u64) {
            let old=ordered_tree_step(terms,stride,address_of(cursor),0);
            if(!overlaps_term(candidate,old)) {
                if(!borrowed) { fact_tree_clear(candidate); }
                return false;
            }
        }
        ordered_tree_retain_owned(terms,stride,candidate,c_function(retain_term));
    }
    let place=ordered_tree_seek(terms,stride,candidate,c_function(fact_tree_compare));
    let output=ordered_tree_insert_slot(terms,stride,place.parent,place.order);
    if(borrowed) {
        clone_term(candidate,output);
    } else {
        unsafe_position<OrderedTree>(output)=unsafe_position<OrderedTree>(candidate);
        unsafe_position<OrderedTree>(candidate)=empty_tree();
    }
    return true;
}

void canonical_normalize(address source,address output) on cpu {
 OrderedTree folded=OrderedTree(address(),0u64,0u64,0u64);
 address bounds=address_of(folded);
 numeric_bounds(source,address(),bounds);
 FactCursor cursor=fact_tree_cursor(source);
 FactCursor minima=fact_tree_cursor(bounds);
 FactView lower=read_internal_fact(address());
 bool lower_started=false;
 while(true){
  address row=fact_tree_next(source,address_of(cursor),0);
  if(row==address()){break;}
  FactView fact=read_fact_fields(row);
  if(fact.kind==FactKind::Minimum||fact.kind==FactKind::Maximum){continue;}
  if(fact.kind==FactKind::Below&&fact.flag==0&&order_identity(fact.first,fact.second)==0){
   if(inspect_fact_scalar(fact.scalar).kind<2){continue;}
  }
  if(fact.kind==FactKind::Index){
   InternalUpper upper=inspect_fact_upper(fact.payload);
   if(upper.present!=0&&upper.distance==0&&order_identity(fact.first,upper.identity)==0){continue;}
  }
  if(fact.kind==FactKind::NonZero){
   if(!lower_started){lower=read_internal_fact(fact_tree_next(bounds,address_of(minima),0));lower_started=true;}
   bool redundant=false;
   while(lower.present!=0&&lower.kind==FactKind::Minimum){
    i32 order=order_identity(lower.first,fact.first);
    if(order>0){break;}
    if(order==0&&lower.value>1u64&&inspect_fact_scalar(lower.scalar).kind==0){redundant=true;break;}
    lower=read_internal_fact(fact_tree_next(bounds,address_of(minima),0));
   }
   if(redundant){continue;}
  }
  fact_tree_insert(output,row);
 }
 FactCursor selected=fact_tree_cursor(bounds);
 FactKey key;
 address raw=unsafe_address(address_bits(address_of(key)));
 while(true){
  FactView bound=read_internal_fact(fact_tree_next(bounds,address_of(selected),0));
  if(bound.present==0){break;}
  if(bound.kind==FactKind::Minimum&&bound.value==0u64){continue;}
  if(bound.kind==FactKind::Maximum&&bound.value==bound.mask){continue;}
  FactScalarView scalar=inspect_fact_scalar(bound.scalar);
  FactView zero=bound;zero.kind=FactKind::Zero;
  if(scalar.kind<2){
   materialize_fact(zero,raw);
   if(fact_tree_contains(source,raw)!=0){continue;}
  }
  materialize_fact(fact_numeric_alias(bound,scalar.kind),raw);
  fact_tree_insert(output,raw);
 }
 fact_tree_clear(bounds);
}

void accept_term(address source,address terms) on cpu {
    if(contradictory_facts(source)!=0) { return; }
    OrderedTree normalized=empty_tree();
    canonical_normalize(source,address_of(normalized));
    add_term(terms,address_of(normalized),false);
}

void either_terms(address left,address right,address output) on cpu {
    let stride=size_of<Term>();
    ordered_tree_clone_owned(left,output,stride,address(),c_function(clone_tree_term));
    FactCursor cursor=ordered_tree_cursor(right,stride);
    while(cursor.front!=0u64) {
        let term=ordered_tree_step(right,stride,address_of(cursor),0);
        add_term(output,term,true);
    }
}

void both_terms(address left,address right,address output) on cpu {
    let stride=size_of<Term>();
    FactCursor first=ordered_tree_cursor(left,stride);
    while(first.front!=0u64) {
        let a=ordered_tree_step(left,stride,address_of(first),0);
        FactCursor second=ordered_tree_cursor(right,stride);
        while(second.front!=0u64) {
            let b=ordered_tree_step(right,stride,address_of(second),0);
            OrderedTree joined=empty_tree();
            array<FactCursor,2> cursors=array<FactCursor,2>(fact_tree_cursor(a),fact_tree_cursor(b));
            fact_tree_collect_merge(a,b,address_of(cursors[0]),0,address_of(joined));
            accept_term(address_of(joined),output);
            fact_tree_clear(address_of(joined));
        }
    }
}

struct OppositeKey { address source; FactKey key; };
struct OppositeBuffer { address records; usize capacity; };

address opposite_at(address records,usize index) on cpu {
    return unsafe_address(address_bits(records)+index*size_of<OppositeKey>());
}

void reserve_opposites(inout OppositeBuffer buffer,usize count) on cpu {
    if(count<=buffer.capacity) { return; }
    let bytes=count*size_of<OppositeKey>();
    let heap=GetProcessHeap();
    let records=buffer.records==address() ? HeapAlloc(heap,0,bytes) : HeapReAlloc(heap,0,buffer.records,bytes);
    if(records==address()) { abort(); }
    buffer.records=records;
    buffer.capacity=count;
}

usize read_opposites(address facts,address records) on cpu {
    FactCursor cursor=fact_tree_cursor(facts);
    u8 unsigned32=u8(u32(BuiltinScalar::U32));
    usize count=0u64;
    while(cursor.front!=0u64) {
        let source=fact_tree_next(facts,address_of(cursor),0);
        let opposite=opposite_fact(source,address_of(unsigned32));
        if(opposite.present!=0) {
            let row=opposite_at(records,count);
            unsafe_position<OppositeKey>(row).source=source;
            let key=unsafe_address(address_bits(address_of(unsafe_position<OppositeKey>(row).key)));
            materialize_fact(opposite,key);
            count+=1u64;
        }
    }
    return count;
}

void resolve_pair(address left,address right,address dropped,address complement,address terms) on cpu {
    OrderedTree joined=empty_tree();
    let output=address_of(joined);
    FactCursor cursor=fact_tree_cursor(left);
    while(cursor.front!=0u64) {
        let fact=fact_tree_next(left,address_of(cursor),0);
        if(fact!=dropped) { fact_tree_insert(output,fact); }
    }
    cursor=fact_tree_cursor(right);
    while(cursor.front!=0u64) {
        let fact=fact_tree_next(right,address_of(cursor),0);
        if(order_fact<0>(complement,fact)!=0) { fact_tree_insert(output,fact); }
    }
    accept_term(output,terms);
    fact_tree_clear(output);
}

void consensus_round(address terms,address additions) on cpu {
    OppositeBuffer buffer=OppositeBuffer(address(),0u64);
    let stride=size_of<Term>();
    FactCursor left=ordered_tree_cursor(terms,stride);
    while(left.front!=0u64) {
        let a=ordered_tree_step(terms,stride,address_of(left),0);
        if(left.front==0u64) { break; }
        reserve_opposites(buffer,unsafe_position<OrderedTree>(a).count);
        let count=read_opposites(a,buffer.records);
        FactCursor right=left;
        while(right.front!=0u64) {
            let b=ordered_tree_step(terms,stride,address_of(right),0);
            usize index=0u64;
            while(index<count) {
                let row=opposite_at(buffer.records,index);
                let key=unsafe_address(address_bits(address_of(unsafe_position<OppositeKey>(row).key)));
                if(fact_tree_contains(b,key)!=0) {
                    resolve_pair(a,b,unsafe_position<OppositeKey>(row).source,key,additions);
                }
                index+=1u64;
            }
        }
    }
    if(buffer.records!=address()) { HeapFree(GetProcessHeap(),0,buffer.records); }
}

void close_terms(address terms) on cpu {
    while(true) {
        OrderedTree additions=empty_tree();
        let added=address_of(additions);
        consensus_round(terms,added);
        FactCursor cursor=ordered_tree_cursor(added,size_of<Term>());
        bool changed=false;
        while(cursor.front!=0u64) {
            let candidate=ordered_tree_step(added,size_of<Term>(),address_of(cursor),0);
            if(add_term(terms,candidate,false)) { changed=true; }
        }
        fact_tree_clear(added);
        if(!changed) { break; }
    }
}

address fold_terms(address terms) on cpu {
    FactCursor cursor=ordered_tree_cursor(terms,size_of<Term>());
    address result=clause_impossible();
    while(cursor.front!=0u64) {
        let row=ordered_tree_step(terms,size_of<Term>(),address_of(cursor),0);
        let leaf=checked_clause_facts(row);
        let combined=combine_clause_either(result,leaf);
        clause_release(result);
        clause_release(leaf);
        result=combined;
    }
    fact_tree_clear(terms);
    return result;
}

struct CanonicalRow { OrderedTree terms; usize consumers; };

address evaluation_row(address records,usize index) on cpu {
    return unsafe_address(address_bits(records)+index*size_of<CanonicalRow>());
}

address row_terms(address row) on cpu {
    return address_of(unsafe_position<CanonicalRow>(row).terms);
}

void finish_use(address row) on cpu {
    unsafe_position<CanonicalRow>(row).consumers-=1u64;
    if(unsafe_position<CanonicalRow>(row).consumers==0u64) { clear_terms(row_terms(row)); }
}

extern "C" address canonical_clause(address root) on cpu {
    TraversalStack stack=TraversalStack(address(),0u64,0u64);
    clause_postorder_push(stack,root);
    CanonicalGraph graph=CanonicalGraph(empty_tree(),IdentityTable(address(),0u64,0u64));
    let owner=address_of(graph);
    condition_node_ids(address_of(stack),owner,1);
    traversal_stack_drop(stack);
    let root_index=condition_node_index(owner,address_bits(unsafe_position<address>(root)));
    let count=graph.nodes.count;
    let records=HeapAlloc(GetProcessHeap(),8,count*size_of<CanonicalRow>());
    if(records==address()) { abort(); }

    usize index=0u64;
    while(index<count) {
        let node=condition_node_at(owner,index);
        if(node.kind==NodeKind::Both || node.kind==NodeKind::Either) {
            unsafe_position<CanonicalRow>(evaluation_row(records,node.first)).consumers+=1u64;
            unsafe_position<CanonicalRow>(evaluation_row(records,node.second)).consumers+=1u64;
        }
        index+=1u64;
    }
    index=0u64;
    while(index<count) {
        let node=condition_node_at(owner,index);
        let terms=row_terms(evaluation_row(records,index));
        if(node.kind==NodeKind::Facts) {
            accept_term(node.facts,terms);
        } else if(node.kind==NodeKind::Both || node.kind==NodeKind::Either) {
            let left=evaluation_row(records,node.first);
            let right=evaluation_row(records,node.second);
            if(node.kind==NodeKind::Either) {
                either_terms(row_terms(left),row_terms(right),terms);
            } else {
                both_terms(row_terms(left),row_terms(right),terms);
            }
            finish_use(left);
            finish_use(right);
        }
        index+=1u64;
    }
    let root_terms=row_terms(evaluation_row(records,root_index));
    close_terms(root_terms);
    let result=fold_terms(root_terms);
    HeapFree(GetProcessHeap(),0,records);
    condition_graph_drop(owner);
    return result;
}
