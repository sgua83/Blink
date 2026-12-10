module bootstrap.output_bindings;
import blink.windows.native_rows;
import bootstrap.fact_key;
import bootstrap.ordered_tree;
import bootstrap.proof_facts;
import bootstrap.proof_origins;

struct OutputBindingCell { OrderedNode links; IdentityKey source; IdentityKey target; };
struct OutputBindingPosition { address match_cell; u64 parent; i32 order; };

address output_binding_cell(OrderedTree tree,u64 index) on cpu {
    return unsafe_address(address_bits(tree.records)+(index-1u64)*size_of<OutputBindingCell>());
}

OutputBindingPosition output_binding_position(OrderedTree tree,address identity) on cpu {
    u64 parent=0u64;
    i32 order=i32(0);
    u64 index=tree.root;
    u64 base=address_bits(tree.records);
    u64 stride=size_of<OutputBindingCell>();
    u64 hdr=size_of<OrderedNode>();
    u32 id_tag=unsafe_position<u32>(identity);
    u64 id_w1=id_tag==0 ? unsafe_position<u64>(unsafe_address(address_bits(identity)+8u64)) : 0u64;
    while(index!=0u64){
        u64 cell_addr=base+(index-1u64)*stride;
        address key=unsafe_address(cell_addr+hdr);
        u32 kt=unsafe_position<u32>(key);
        if(id_tag!=kt){
            order=id_tag<kt ? -i32(1) : i32(1);
        }else if(id_tag==0){
            u64 kw1=unsafe_position<u64>(unsafe_address(cell_addr+hdr+8u64));
            order=id_w1==kw1 ? i32(0) : (id_w1<kw1 ? -i32(1) : i32(1));
        }else{
            order=order_identity(identity,key);
        }
        if(order==i32(0)){return OutputBindingPosition(unsafe_address(cell_addr),parent,order);}
        parent=index;
        OrderedNode links=unsafe_position<OrderedNode>(unsafe_address(cell_addr));
        index=order<i32(0) ? links.left : links.right;
    }
    return OutputBindingPosition(address(),parent,order);
}

void store_output_binding(address owner,IdentityKey source,IdentityKey target,OutputBindingPosition position) on cpu {
    address cell=ordered_tree_prepare(owner,size_of<OutputBindingCell>());
    unsafe_position<OutputBindingCell>(cell).source=source;
    unsafe_position<OutputBindingCell>(cell).target=target;
    ordered_tree_publish(owner,size_of<OutputBindingCell>(),position.parent,position.order);
}

extern "C" void write_output_binding(address owner,address source,address target) on cpu {
    OutputBindingPosition position=output_binding_position(unsafe_position<OrderedTree>(owner),source);
    IdentityKey value=make_key_identity(capture_key_identity(target));
    if(position.match_cell==address()){
        store_output_binding(owner,make_key_identity(capture_key_identity(source)),value,position);
    }else{
        unsafe_position<OutputBindingCell>(position.match_cell).target=value;
    }
}

void collect_output_row(address owner,address origins,usize count,usize result,usize entry) on cpu {
    IdentityKey target=make_key_identity(NumericIdentity(IdentityKind::Register,result,0u64,0u64));
    usize index=0u64;
    while(index<count){
        address source=unsafe_address(address_bits(origins)+index*size_of<IdentityKey>());
        NumericIdentity key=capture_key_identity(source);
        if(key.kind==IdentityKind::TaskCompletion||
            (key.kind==IdentityKind::Register&&key.first>=entry&&key.first!=result)){
            OutputBindingPosition position=output_binding_position(unsafe_position<OrderedTree>(owner),source);
            if(position.match_cell==address()){store_output_binding(owner,make_key_identity(key),target,position);}
        }
        index+=1u64;
    }
}

extern "C" void collect_output_bindings(address owner,address rows,address registers,usize count,usize entry) on cpu {
    usize width=min(unsafe_position<OrderedTree>(rows).count,count);
    usize component=0u64;
    while(component<width){
        OrderedTree row=unsafe_position<OrderedTree>(origin_row(rows,component));
        address reg=unsafe_address(address_bits(registers)+component*size_of<usize>());
        collect_output_row(owner,row.records,row.count,unsafe_position<usize>(reg),entry);
        component+=1u64;
    }
}

extern "C" address find_output_binding(address owner,address source) on cpu {
    OutputBindingPosition position=output_binding_position(unsafe_position<OrderedTree>(owner),source);
    if(position.match_cell==address()){return address();}
    return unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(position.match_cell).target)));
}

void append_mapped_origin(address row,usize index,address source,address bindings) on cpu {
    let target=find_output_binding(bindings,source);
    origin_list_insert(row,index,target==address() ? source : target);
}

void bind_origin_row(address output,OrderedTree original,address bindings) on cpu {
    usize index=0u64;
    while(index<original.count){
        let identity=unsafe_address(address_bits(original.records)+index*size_of<IdentityKey>());
        append_mapped_origin(output,index,identity,bindings);
        index+=1u64;
    }
}

void bind_output_origins(address context,ProofOutputFields fields,cfn<void,address,usize> capture_numeric) on cpu
    requires nonzero(capture_numeric) {
    let captured=fields.registers!=address();
    let available=unsafe_position<OrderedTree>(fields.origins).count;
    let count=captured ? fields.register_count : available;
    origin_rows_resize(fields.mapped_origins,count);
    usize component=0u64;
    while(component<count){
        let output=origin_row(fields.mapped_origins,component);
        if(component<available){
            bind_origin_row(output,unsafe_position<OrderedTree>(origin_row(fields.origins,component)),fields.bindings);
        }
        if(captured){
            if(unsafe_position<OrderedTree>(output).count==0u64){
                let slot=unsafe_address(address_bits(fields.registers)+component*size_of<usize>());
                let key=make_key_identity(NumericIdentity(IdentityKind::Register,unsafe_position<usize>(slot),0u64,0u64));
                let identity=unsafe_address(address_bits(address_of(key)));
                append_mapped_origin(output,0u64,identity,fields.bindings);
            }
            capture_numeric(context,component);
        }
        component+=1u64;
    }
}

void bind_output_domains(ProofOutputFields fields) on cpu {
    usize component=0u64;
    while(component<fields.domain_count){
        let offset=component*size_of<OrderedTree>();
        let original=unsafe_address(address_bits(fields.domains)+offset);
        let output=unsafe_address(address_bits(fields.mapped_domains)+offset);
        unsafe_position<OrderedTree>(output)=OrderedTree(address(),0u64,0u64,0u64);
        FactCursor cursor=domain_tree_cursor(original);
        let position=address_of(cursor);
        let domain=domain_tree_next(original,position,0);
        while(domain!=address()){
            IndexDomainKey scratch;
            let bytes=unsafe_address(address_bits(address_of(scratch)));
            let mapped=rename_index_domain(domain,bytes,fields.bindings,c_function(find_output_binding));
            domain_tree_insert(output,mapped);
            domain=domain_tree_next(original,position,0);
        }
        component+=1u64;
    }
}

extern "C" void bind_output_proof(address context,ProofOutputFields fields,ProofOutputHost host) on cpu
    requires nonzero(host.bind_address) requires nonzero(host.bind_view)
    requires nonzero(host.capture_numeric) requires nonzero(host.conditions) {
    usize index=0u64;
    while(index<fields.addresses){host.bind_address(context,index);index+=1u64;}
    index=0u64;
    while(index<fields.views){host.bind_view(context,index);index+=1u64;}
    bind_output_origins(context,fields,host.capture_numeric);
    bind_output_domains(fields);
    host.conditions(context);
}

extern "C" OutputBindingEntry next_output_binding(address owner,address cursor) on cpu {
    OrderedTree tree=unsafe_position<OrderedTree>(owner);
    u64 previous=unsafe_position<u64>(cursor);
    u64 index=previous==0u64 ? ordered_tree_first(tree,size_of<OutputBindingCell>())
        : ordered_tree_next(tree,size_of<OutputBindingCell>(),previous);
    unsafe_position<u64>(cursor)=index;
    if(index==0u64){return OutputBindingEntry(address(),address());}
    address cell=output_binding_cell(tree,index);
    return OutputBindingEntry(unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(cell).source))),
        unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(cell).target))));
}

struct ProofEqualityGroup { OrderedNode links; address representative; };

extern "C" i32 order_proof_equality_group(address key,address entry) on cpu {
    return order_identity(key,unsafe_position<address>(entry));
}

void collect_proof_equality_groups(address row,address roots,address groups) on cpu {
    let origins=unsafe_position<OrderedTree>(row);
    usize index=0u64;
    while(index<origins.count){
        let identity=unsafe_address(address_bits(origins.records)+index*size_of<IdentityKey>());
        let root=find_output_binding(roots,identity);
        if(root!=address()){
            let place=ordered_tree_seek(groups,size_of<ProofEqualityGroup>(),root,c_function(order_proof_equality_group));
            if(place.entry==address()){
                let slot=ordered_tree_insert_slot(groups,size_of<ProofEqualityGroup>(),place.parent,place.order);
                unsafe_position<address>(slot)=root;
            }
        }
        index+=1u64;
    }
}

void append_proof_equality_members(address row,address roots,address groups) on cpu {
    u64 cursor=0u64;
    while(true){
        let member=next_output_binding(roots,address_of(cursor));
        if(member.source==address()){return;}
        let place=ordered_tree_seek(groups,size_of<ProofEqualityGroup>(),member.target,c_function(order_proof_equality_group));
        if(place.entry!=address()&&!origin_list_contains(row,member.source)){
            origin_list_insert(row,unsafe_position<OrderedTree>(row).count,member.source);
        }
    }
}

extern "C" void extend_proof_origins(address roots,address rows) on cpu {
    if(unsafe_position<OrderedTree>(roots).count==0u64){return;}
    OrderedTree groups=OrderedTree(address(),0u64,0u64,0u64);
    usize component=0u64;
    while(component<unsafe_position<OrderedTree>(rows).count){
        let row=origin_row(rows,component);
        collect_proof_equality_groups(row,roots,address_of(groups));
        if(groups.count!=0u64){
            append_proof_equality_members(row,roots,address_of(groups));
            groups.root=0u64;
            groups.count=0u64;
        }
        component+=1u64;
    }
    fact_tree_clear(address_of(groups));
}

void copy_output_bindings_reuse(address original,address output) on cpu {
    OrderedTree src = unsafe_position<OrderedTree>(original);
    if (src.count == 0u64) {
        ordered_tree_reset(output);
        return;
    }
    OrderedTree dst = unsafe_position<OrderedTree>(output);
    let stride = size_of<OutputBindingCell>();
    if (dst.capacity < src.count) {
        ordered_tree_resize(output, dst, stride, src.count);
        dst = unsafe_position<OrderedTree>(output);
    }
    copy_bytes(dst.records, src.records, src.count * stride);
    unsafe_position<OrderedTree>(output).root = src.root;
    unsafe_position<OrderedTree>(output).count = src.count;
}

extern "C" void copy_output_bindings(address original,address output) on cpu {
    ordered_tree_copy(original,output,size_of<OutputBindingCell>());
}

extern "C" u32 same_output_bindings(address left,address right) on cpu {
    OrderedTree a=unsafe_position<OrderedTree>(left);
    OrderedTree b=unsafe_position<OrderedTree>(right);
    if(a.count!=b.count){return 0;}
    u64 i=0u64;
    u64 j=0u64;
    while(true){
        OutputBindingEntry x=next_output_binding(left,address_of(i));
        if(x.source==address()){return 1;}
        OutputBindingEntry y=next_output_binding(right,address_of(j));
        if(order_identity(x.source,y.source)!=0||order_identity(x.target,y.target)!=0){return 0;}
    }
}

struct RootResult { address root; bool present; };

RootResult root_of(address roots,address identity,bool linked) on cpu {
    address first=find_output_binding(roots,identity);
    if(first==address()){return RootResult(identity,false);}
    address parent=first;
    if(linked){
        while(true){
            address next=find_output_binding(roots,parent);
            if(next==address()||order_identity(next,parent)==0){break;}
            parent=next;
        }
    }
    return RootResult(parent,true);
}

void flatten_equality_roots(address roots) on cpu {
    u64 cursor=0u64;
    while(true){
        OutputBindingEntry entry=next_output_binding(roots,address_of(cursor));
        if(entry.source==address()){return;}
        // Each parent precedes its members, so the parent's entry is already final.
        address parent=find_output_binding(roots,entry.target);
        if(parent!=address()&&order_identity(parent,entry.target)!=0){
            unsafe_position<IdentityKey>(entry.target)=make_key_identity(capture_key_identity(parent));
        }
    }
}

struct EqualityChanges { bool merged; u32 changed; };

EqualityChanges add_equality_root(address roots,address key,EqualityChanges prior) on cpu {
    let equality = read_fact_fields(key);
    let left = root_of(roots, equality.first, prior.merged);
    let right = root_of(roots, equality.second, prior.merged);
    let order = order_identity(left.root, right.root);
    if (order == i32(0)) { return prior; }
    let child = order < i32(0) ? right : left;
    IdentityKey parent_key = make_key_identity(capture_key_identity(order < i32(0) ? left.root : right.root));
    let parent = unsafe_address(address_bits(address_of(parent_key)));
    if (child.present) { write_output_binding(roots, child.root, parent); }
    if (!left.present) { write_output_binding(roots, equality.first, parent); }
    if (!right.present) { write_output_binding(roots, equality.second, parent); }
    return EqualityChanges(prior.merged || child.present, 1);
}

extern "C" u32 extend_equality_roots(address roots,address facts) on cpu {
    FactCursor cursor = fact_tree_cursor(facts);
    EqualityChanges changes = EqualityChanges(false, 0);
    while (true) {
        let key = fact_tree_next(facts, address_of(cursor), 0);
        if (key == address() || unsafe_position<FactKind>(key) != FactKind::Equal) { break; }
        changes = add_equality_root(roots, key, changes);
    }
    if (changes.merged) { flatten_equality_roots(roots); }
    return changes.changed;
}

struct ComputedRoot { IndexDomainKey expression; IdentityKey result; };
struct ComputedBinaryKey {
    DomainKind domain;
    u32 reserved;
    u32 expression;
    u8 operation;
    u8 scalar;
    OperandKey first;
    OperandKey second;
    u64 tail;
};

address computed_field(address domain,u64 offset) on cpu {
    return unsafe_address(address_bits(domain) + offset);
}

void remember_computed(address produced,address equalities,address domain,address result) on cpu {
    let stride = size_of<OrderedNode>() + size_of<ComputedRoot>();
    let found = ordered_tree_seek(produced, stride, domain, c_function(order_domain));
    if (found.entry == address()) {
        let entry = ordered_tree_insert_slot(produced, stride, found.parent, found.order);
        copy_bytes(entry, domain, size_of<IndexDomainKey>());
        unsafe_position<ComputedRoot>(entry).result = make_key_identity(capture_key_identity(result));
        return;
    }
    let first = unsafe_address(address_bits(address_of(unsafe_position<ComputedRoot>(found.entry).result)));
    let order = order_identity(first, result);
    if (order == i32(0)) { return; }
    FactKey fact = FactKey(array<u64,18>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    let left = order < i32(0) ? first : result;
    let right = order < i32(0) ? result : first;
    let fact_slot = unsafe_address(address_bits(address_of(fact)));
    materialize_fact(FactView(1, FactKind::Equal, left, right, address(), address(), 0u64, 0u64, 0, 0), fact_slot);
    fact_tree_insert(equalities, fact_slot);
}

void remember_inverse(address produced,address equalities,address domain,address result) on cpu {
    // The binary operands follow the Computed tag and the expression header.
    if (unsafe_position<u32>(computed_field(domain, 8u64)) != 0) { return; }
    let op = unsafe_position<u8>(computed_field(domain, 12u64));
    if (op != u8(0) && op != u8(1)) { return; }
    let left = computed_field(domain, 16u64);
    let right = computed_field(left, size_of<OperandKey>());
    let swap = op == u8(0) && unsafe_position<OperandKind>(left) == OperandKind::Constant;
    let first = swap ? right : left;
    let second = swap ? left : right;
    if (unsafe_position<OperandKind>(first) != OperandKind::Value ||
        unsafe_position<OperandKind>(second) != OperandKind::Constant) { return; }

    IdentityKey input = make_key_identity(capture_key_identity(computed_field(first, 8u64)));
    let known = capture_key_operand(second);
    let constant = make_key_operand(known);
    let resolved = make_key_operand(NumericOperand(OperandKind::Value, capture_key_identity(result), known.scalar, 0u64));
    ComputedBinaryKey inverse = ComputedBinaryKey(DomainKind::Computed, 0, 0, op == u8(0) ? u8(1) : u8(0),
        unsafe_position<u8>(computed_field(domain, 13u64)), resolved, constant, 0u64);
    remember_computed(produced, equalities, unsafe_address(address_bits(address_of(inverse))), unsafe_address(address_bits(address_of(input))));
}

void remember_expression(address roots,address produced,address equalities,address source) on cpu {
    IndexDomainKey normalized = IndexDomainKey(array<u64,13>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    let fact = read_fact_fields(source);
    let scratch = unsafe_address(address_bits(address_of(normalized)));
    let domain = rename_index_domain(fact.payload, scratch, roots, c_function(find_output_binding));
    let mapped = find_output_binding(roots, fact.first);
    remember_computed(produced, equalities, domain, mapped == address() ? fact.first : mapped);
    if (mapped != address()) { remember_inverse(produced, equalities, domain, mapped); }
}

u32 resolve_computed_roots(address roots,address sources,usize count) on cpu {
    u32 changed = 0;
    OrderedTree produced = OrderedTree(address(), 0u64, 0u64, 0u64);
    OrderedTree equalities = OrderedTree(address(), 0u64, 0u64, 0u64);
    while (true) {
        usize index = 0u64;
        while (index < count) {
            let slot = computed_field(sources, index * size_of<address>());
            remember_expression(roots, address_of(produced), address_of(equalities), unsafe_position<address>(slot));
            index += 1u64;
        }
        if (equalities.count == 0u64) { break; }
        changed |= extend_equality_roots(roots, address_of(equalities));
        produced.root = 0u64;
        produced.count = 0u64;
        equalities.root = 0u64;
        equalities.count = 0u64;
    }
    fact_tree_clear(address_of(equalities));
    fact_tree_clear(address_of(produced));
    return changed;
}

bool is_computed_fact(FactView fact) on cpu {
    return fact.kind == FactKind::Index && unsafe_position<DomainKind>(fact.payload) == DomainKind::Computed;
}

struct ComputedSources { address records; usize count; usize capacity; };

void append_computed_source(inout ComputedSources sources,address fact) on cpu {
    if (sources.count == sources.capacity) {
        let capacity = sources.capacity == 0u64 ? 8u64 : sources.capacity * 2u64;
        sources.records = realloc_bytes(sources.records, capacity * size_of<address>());
        sources.capacity = capacity;
    }
    unsafe_position<address>(computed_field(sources.records, sources.count * size_of<address>())) = fact;
    sources.count += 1u64;
}

void collect_computed_sources(inout ComputedSources sources,address facts) on cpu {
    FactCursor cursor = fact_tree_kind_range(facts, u32(FactKind::Index), u32(FactKind::Index));
    while (true) {
        let key = fact_tree_next(facts, address_of(cursor), 0);
        if (key == address()) { break; }
        if (is_computed_fact(read_fact_fields(key))) { append_computed_source(sources, key); }
    }
}

extern "C" u32 close_computed_facts(address roots,address environment,address additions) on cpu {
    ComputedSources sources = ComputedSources(address(), 0u64, 0u64);
    collect_computed_sources(sources, environment);
    if (additions != address()) { collect_computed_sources(sources, additions); }
    if (sources.count < 2u64) {
        if (sources.records != address()) { free_bytes(sources.records); }
        return 0;
    }
    let changed = resolve_computed_roots(roots, sources.records, sources.count);
    free_bytes(sources.records);
    return changed;
}

bool adds_equality_roots(address original,address additions) on cpu {
    FactCursor cursor = fact_tree_cursor(additions);
    while (true) {
        let key = fact_tree_next(additions, address_of(cursor), 0);
        if (key == address()) { return false; }
        let kind = unsafe_position<FactKind>(key);
        if (kind == FactKind::Equal) {
            let fact = read_fact_fields(key);
            let left = find_output_binding(original, fact.first);
            let right = find_output_binding(original, fact.second);
            if (left == address() || right == address() || order_identity(left, right) != 0) { return true; }
        } else if (kind == FactKind::Index) {
            if (is_computed_fact(read_fact_fields(key))) { return true; }
        } else { return false; }
    }
}

extern "C" u32 additional_equality_roots_reuse(address environment,address original,address additions,address output) on cpu {
    if (!adds_equality_roots(original, additions)) { return 0; }
    copy_output_bindings_reuse(original, output);
    u32 changed = extend_equality_roots(output, additions);
    changed |= close_computed_facts(output, environment, additions);
    if (changed == 0) {
        ordered_tree_reset(output);
        return 0;
    }
    return 1;
}

extern "C" u32 additional_equality_roots(address environment,address original,address additions,address output) on cpu {
    if (!adds_equality_roots(original, additions)) { return 0; }
    copy_output_bindings(original, output);
    u32 changed = extend_equality_roots(output, additions);
    changed |= close_computed_facts(output, environment, additions);
    if (changed == 0) {
        fact_tree_clear(output);
        return 0;
    }
    return 1;
}

address member_slot(EqualityMembers members,usize index) on cpu {
    return unsafe_address(address_bits(members.records) + index * size_of<OutputBindingEntry>());
}

OutputBindingEntry read_member(EqualityMembers members,usize index) on cpu {
    return unsafe_position<OutputBindingEntry>(member_slot(members, index));
}

void write_member(EqualityMembers members,usize index,OutputBindingEntry entry) on cpu {
    unsafe_position<OutputBindingEntry>(member_slot(members, index)) = entry;
}

void sift_members(EqualityMembers members,usize start,usize end) on cpu {
    usize root = start;
    let entry = read_member(members, root);
    while (root < end / 2u64) {
        usize child = root * 2u64 + 1u64;
        let left = read_member(members, child);
        let next = left;
        if (child + 1u64 < end) {
            let right = read_member(members, child + 1u64);
            if (order_identity(left.target, right.target) < 0) {
                child += 1u64;
                next = right;
            }
        }
        if (order_identity(entry.target, next.target) >= 0) { break; }
        write_member(members, root, next);
        root = child;
    }
    write_member(members, root, entry);
}

void order_members(EqualityMembers members) on cpu {
    usize root = members.count / 2u64;
    while (root > 0u64) {
        root -= 1u64;
        sift_members(members, root, members.count);
    }
    usize end = members.count;
    while (end > 1u64) {
        end -= 1u64;
        let first = read_member(members, 0u64);
        write_member(members, 0u64, read_member(members, end));
        write_member(members, end, first);
        sift_members(members, 0u64, end);
    }
}

extern "C" EqualityMembers fill_equality_members(address roots,address buffer) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(roots);
    let count = tree.count;
    if (count == 0u64) {
        unsafe_position<EqualityMemberBuffer>(buffer).count = 0u64;
        return EqualityMembers(address(), 0u64);
    }
    EqualityMemberBuffer stored = unsafe_position<EqualityMemberBuffer>(buffer);
    if (stored.capacity < count) {
        let capacity = max(count, stored.capacity == 0u64 ? 16u64 : stored.capacity * 2u64);
        let records = alloc_bytes(capacity * size_of<OutputBindingEntry>());
        if (stored.records != address()) { free_bytes(stored.records); }
        stored.records = records;
        stored.capacity = capacity;
        unsafe_position<EqualityMemberBuffer>(buffer).records = records;
        unsafe_position<EqualityMemberBuffer>(buffer).capacity = capacity;
    }
    unsafe_position<EqualityMemberBuffer>(buffer).count = count;
    let members = EqualityMembers(stored.records, count);
    usize index = 0u64;
    while (index < count) {
        address cell = output_binding_cell(tree, index + 1u64);
        let src = unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(cell).source)));
        let dst = unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(cell).target)));
        write_member(members, index, OutputBindingEntry(src, dst));
        index += 1u64;
    }
    order_members(members);
    return members;
}

extern "C" EqualityMembers build_equality_members(address roots) on cpu {
    OrderedTree tree = unsafe_position<OrderedTree>(roots);
    let count = tree.count;
    if (count == 0u64) { return EqualityMembers(address(), 0u64); }
    let records = alloc_bytes(count * size_of<OutputBindingEntry>());
    let members = EqualityMembers(records, count);
    usize index = 0u64;
    while (index < count) {
        address cell = output_binding_cell(tree, index + 1u64);
        let src = unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(cell).source)));
        let dst = unsafe_address(address_bits(address_of(unsafe_position<OutputBindingCell>(cell).target)));
        write_member(members, index, OutputBindingEntry(src, dst));
        index += 1u64;
    }
    order_members(members);
    return members;
}

extern "C" void release_equality_members(address records) on cpu {
    if (records != address()) { free_bytes(records); }
}

usize first_equality_member(EqualityMembers members,address root) on cpu {
    usize begin = 0u64;
    usize end = members.count;
    while (begin < end) {
        let middle = begin + (end - begin) / 2u64;
        if (order_identity(read_member(members, middle).target, root) < 0) { begin = middle + 1u64; }
        else { end = middle; }
    }
    return begin;
}

struct AliasProjection {
    address environment;
    address facts;
    address roots;
    EqualityMembers members;
    address previous;
    address output;
};

void append_alias_fact_tree(AliasProjection query,FactView original,address member) on cpu {
    FactView fact = original;
    fact.first = member;
    FactKey key = FactKey(array<u64,18>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    let slot = unsafe_address(address_bits(address_of(key)));
    materialize_fact(fact, slot);
    if (fact_tree_contains(query.environment, slot) == 0 && fact_tree_contains(query.facts, slot) == 0) {
        fact_tree_insert(query.output, slot);
    }
}

void append_alias_fact_slice(AliasProjection query,FactView original,address member) on cpu {
    FactView fact = original;
    fact.first = member;
    FactKey key = FactKey(array<u64,18>(0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64, 0u64));
    let slot = unsafe_address(address_bits(address_of(key)));
    materialize_fact(fact, slot);
    if (fact_tree_contains(query.environment, slot) == 0 && fact_tree_contains(query.facts, slot) == 0) {
        fact_slice_push(query.output, slot);
    }
}

void project_alias_members_tree(AliasProjection query,FactView fact,address root,address previous) on cpu {
    usize index = first_equality_member(query.members, root);
    while (index < query.members.count) {
        let entry = read_member(query.members, index);
        if (order_identity(entry.target, root) != 0) { break; }
        index += 1u64;
        if (order_identity(entry.source, fact.first) == 0) { continue; }
        if (previous != address()) {
            let old = find_output_binding(query.previous, entry.source);
            if (old != address() && order_identity(old, previous) == 0) { continue; }
        }
        append_alias_fact_tree(query, fact, entry.source);
    }
}

void project_alias_members_slice(AliasProjection query,FactView fact,address root,address previous) on cpu {
    usize index = first_equality_member(query.members, root);
    while (index < query.members.count) {
        let entry = read_member(query.members, index);
        if (order_identity(entry.target, root) != 0) { break; }
        index += 1u64;
        if (order_identity(entry.source, fact.first) == 0) { continue; }
        if (previous != address()) {
            let old = find_output_binding(query.previous, entry.source);
            if (old != address() && order_identity(old, previous) == 0) { continue; }
        }
        append_alias_fact_slice(query, fact, entry.source);
    }
}

void mark_changed_runs(address previous,EqualityMembers members,address flags) on cpu {
    usize begin = 0u64;
    while (begin < members.count) {
        let root = read_member(members, begin).target;
        usize end = begin + 1u64;
        while (end < members.count && order_identity(read_member(members, end).target, root) == 0) {
            end += 1u64;
        }
        u8 changed = u8(0);
        if (end - begin > 1u64) {
            let first_old = find_output_binding(previous, read_member(members, begin).source);
            if (first_old == address()) {
                changed = u8(1);
            } else {
                usize idx = begin + 1u64;
                while (idx < end) {
                    let old = find_output_binding(previous, read_member(members, idx).source);
                    if (old == address() || order_identity(old, first_old) != 0) {
                        changed = u8(1);
                        break;
                    }
                    idx += 1u64;
                }
            }
        }
        usize k = begin;
        while (k < end) {
            unsafe_position<u8>(unsafe_address(address_bits(flags) + k)) = changed;
            k += 1u64;
        }
        begin = end;
    }
}

void project_alias_source_tree(AliasProjection query,address source,address changed_flags) on cpu {
    let inherited = changed_flags != address();
    FactCursor cursor = fact_tree_kind_range(source, u32(FactKind::Index), u32(FactKind::Zero));
    while (true) {
        let key = fact_tree_next(source, address_of(cursor), 0);
        if (key == address()) { break; }
        let kind = unsafe_position<FactKind>(key);
        if (kind == FactKind::Below) { continue; }
        let fact = read_fact_fields(key);
        let root = find_output_binding(query.roots, fact.first);
        if (root == address()) { continue; }
        if (inherited) {
            usize first = first_equality_member(query.members, root);
            if (first >= query.members.count || unsafe_position<u8>(unsafe_address(address_bits(changed_flags) + first)) == u8(0)) {
                continue;
            }
        }
        let previous = inherited ? find_output_binding(query.previous, fact.first) : address();
        if (previous != address() && order_identity(previous, fact.first) != 0) { continue; }
        project_alias_members_tree(query, fact, root, previous);
    }
}

void project_alias_source_slice(AliasProjection query,address source,address changed_flags) on cpu {
    let inherited = changed_flags != address();
    FactCursor cursor = fact_tree_kind_range(source, u32(FactKind::Index), u32(FactKind::Zero));
    while (true) {
        let key = fact_tree_next(source, address_of(cursor), 0);
        if (key == address()) { break; }
        let kind = unsafe_position<FactKind>(key);
        if (kind == FactKind::Below) { continue; }
        let fact = read_fact_fields(key);
        let root = find_output_binding(query.roots, fact.first);
        if (root == address()) { continue; }
        if (inherited) {
            usize first = first_equality_member(query.members, root);
            if (first >= query.members.count || unsafe_position<u8>(unsafe_address(address_bits(changed_flags) + first)) == u8(0)) {
                continue;
            }
        }
        let previous = inherited ? find_output_binding(query.previous, fact.first) : address();
        if (previous != address() && order_identity(previous, fact.first) != 0) { continue; }
        project_alias_members_slice(query, fact, root, previous);
    }
}

extern "C" void project_alias_facts_slice(address environment,address facts,address roots,EqualityMembers members,
    address previous,address output_slice) on cpu {
    if (members.count == 0u64) { return; }
    let query = AliasProjection(environment, facts, roots, members, previous, output_slice);
    if (unsafe_position<OrderedTree>(facts).count != 0u64) {
        project_alias_source_slice(query, facts, address());
    }
    if (previous != address() && unsafe_position<OrderedTree>(environment).count != 0u64) {
        address flags = alloc_bytes(members.count);
        mark_changed_runs(previous, members, flags);
        project_alias_source_slice(query, environment, flags);
        free_bytes(flags);
    }
}

extern "C" void project_alias_facts(address environment,address facts,address roots,EqualityMembers members,
    address previous,address output) on cpu {
    if (members.count == 0u64) { return; }
    let query = AliasProjection(environment, facts, roots, members, previous, output);
    if (unsafe_position<OrderedTree>(facts).count != 0u64) {
        project_alias_source_tree(query, facts, address());
    }
    if (previous != address() && unsafe_position<OrderedTree>(environment).count != 0u64) {
        address flags = alloc_bytes(members.count);
        mark_changed_runs(previous, members, flags);
        project_alias_source_tree(query, environment, flags);
        free_bytes(flags);
    }
}
