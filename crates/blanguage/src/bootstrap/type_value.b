module bootstrap.type_value;
import blink.windows.native_rows;
import bootstrap.active_types;
import bootstrap.ordered_tree;
import bootstrap.signatures;
import bootstrap.ast_storage;
import bootstrap.instance_domain;
import codec.type_layout;

struct MessageWriter { address data; u64 length; u64 capacity; };

void write_bytes(inout MessageWriter out, address bytes, u64 count) on cpu {
    if (count == 0u64) { return; }
    u64 needed = out.length + count;
    if (needed > out.capacity) {
        u64 capacity = out.capacity == 0u64 ? 128u64 : out.capacity * 2u64;
        while (capacity < needed) { capacity *= 2u64; }
        out.data = realloc_bytes(out.data, capacity);
        out.capacity = capacity;
    }
    copy_bytes(unsafe_address(address_bits(out.data) + out.length), bytes, count);
    out.length = needed;
}

void write_text<const N:u32>(inout MessageWriter out, read array<u8, N> value) on cpu {
    write_bytes(out, address_of(value[0]), u64(N));
}

void write_name(inout MessageWriter out, NameBytes value) on cpu {
    write_bytes(out, value.bytes, value.length);
}

void write_u64(inout MessageWriter out, u64 value) on cpu {
    array<u8, 20> digits;
    address base = address_of(digits[0]);
    u64 at = 20u64;
    u64 remaining = value;
    while (at == 20u64 || remaining != 0u64) {
        at -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(base) + at)) = u8(48u64 + remaining % 10u64);
        remaining /= 10u64;
    }
    write_bytes(out, unsafe_address(address_bits(base) + at), 20u64 - at);
}

enum Msg:u32 {
    Contracts=0; Texture=1; Void=2; Never=3; Tile=4; TaskArguments=5; TaskOverflow=6;
    OwnedArguments=7; ReleaseForm=8; ReleaseShape=9; DatasetView=10; DatasetViewSpaced=11;
    OwnedCycle=12; ReleaseResult=13; ResultArguments=14; ResultType=15; ResultTile=16;
    ResultOverflow=17; ArrayArguments=18; ArrayType=19; ArrayTile=20; ArrayLength=21;
    ArrayOverflow=22; BuiltinArguments=23; RecordType=24; RecordTile=25; RecordValue=26;
    RecordCycle=27; EnumScalar=28; VariantScalar=29; DuplicateVariantName=30;
    DuplicateTag=31; VariantTile=32; VariantOverflow=33; FieldOverflow=34; AlignedOverflow=35;
};

void fail_static<const N:u32>(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, Site site, u64 index, u32 code, read array<u8, N> message) on cpu
    requires nonzero(failure) {
    failure(context, site, index, code, NameBytes(address_of(message[0]), u64(N)));
}

void fail_msg_a(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, Site site, u64 index, Msg msg) on cpu
    requires nonzero(failure) {
    if (msg == Msg::Contracts) { fail_static(failure, context, site, index, 225, "输入／输出合同属于cfn函数签名"); }
    else if (msg == Msg::Texture) { fail_static(failure, context, site, index, 239, "texture2d／texture3d 只能作为 read 资源参数，不能作为普通值存储或返回"); }
    else if (msg == Msg::Void) { fail_static(failure, context, site, index, 228, "void 只能表示函数无返回值，不能作为数据类型"); }
    else if (msg == Msg::Never) { fail_static(failure, context, site, index, 228, "never 表示函数没有正常返回路径，不提供可存储的数据值"); }
    else if (msg == Msg::Tile) { fail_static(failure, context, site, index, 207, "tile<T> 只能作为 cooperative 函数的只读借用参数，不能存储或返回"); }
    else if (msg == Msg::TaskArguments) { fail_static(failure, context, site, index, 224, "任务类型需要一个类型实参"); }
    else if (msg == Msg::TaskOverflow) { fail_static(failure, context, site, index, 224, "任务错误载荷布局过大"); }
    else if (msg == Msg::OwnedArguments) { fail_static(failure, context, site, index, 224, "owned<T,F>需要载荷类型与静态释放函数"); }
    else if (msg == Msg::ReleaseForm) { fail_static(failure, context, site, index, 224, "释放函数由载荷推导泛型，声明处使用函数名称"); }
    else if (msg == Msg::ReleaseShape) { fail_static(failure, context, site, index, 224, "释放函数必须是接收一个按值载荷并返回void的普通on cpu函数"); }
    else if (msg == Msg::DatasetView) { fail_static(failure, context, site, index, 33, "dataset元素不能保存view借用"); }
    else if (msg == Msg::DatasetViewSpaced) { fail_static(failure, context, site, index, 33, "dataset 元素不能保存view借用"); }
    else if (msg == Msg::OwnedCycle) { fail_static(failure, context, site, index, 224, "释放函数的载荷合同不能递归要求同一拥有包装"); }
    else if (msg == Msg::ReleaseResult) { fail_static(failure, context, site, index, 224, "释放函数必须返回void"); }
    else if (msg == Msg::ResultArguments) { fail_static(failure, context, site, index, 269, "result<T,E> 需要成功及错误两个类型"); }
    else if (msg == Msg::ResultType) { fail_static(failure, context, site, index, 269, "结果实参需要类型"); }
    else if (msg == Msg::ResultTile) { fail_static(failure, context, site, index, 269, "tile 是执行域借用，不能作为拥有结果载荷"); }
    else { fail_static(failure, context, site, index, 269, "结果布局超过 u32 字节地址范围"); }
}

void fail_msg_b(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, Site site, u64 index, Msg msg) on cpu
    requires nonzero(failure) {
    if (msg == Msg::ArrayArguments) { fail_static(failure, context, site, index, 238, "array<T,N> 需要元素类型和固定长度"); }
    else if (msg == Msg::ArrayType) { fail_static(failure, context, site, index, 238, "array 首参数需要值类型"); }
    else if (msg == Msg::ArrayTile) { fail_static(failure, context, site, index, 238, "tile 是执行域借用，不能作为拥有数组元素"); }
    else if (msg == Msg::ArrayLength) { fail_static(failure, context, site, index, 238, "array 长度需要 u32 编译期表达式"); }
    else if (msg == Msg::ArrayOverflow) { fail_static(failure, context, site, index, 238, "array 布局超过 u32 字节地址范围"); }
    else if (msg == Msg::BuiltinArguments) { fail_static(failure, context, site, index, 232, "内置数值类型不接受记录类型实参"); }
    else if (msg == Msg::RecordType) { fail_static(failure, context, site, index, 232, "此记录位置需要普通值类型"); }
    else if (msg == Msg::RecordTile) { fail_static(failure, context, site, index, 232, "tile借用不能作为拥有类型实参"); }
    else if (msg == Msg::RecordValue) { fail_static(failure, context, site, index, 235, "记录 const 实参需要 u32 编译期表达式"); }
    else if (msg == Msg::RecordCycle) { fail_static(failure, context, site, index, 32, "结构体不能递归包含自身"); }
    else if (msg == Msg::EnumScalar) { fail_static(failure, context, site, index, 268, "编号枚举的表示类型需要整数标量"); }
    else if (msg == Msg::VariantScalar) { fail_static(failure, context, site, index, 268, "带载荷变体的表示类型需要 u32 或 i32"); }
    else if (msg == Msg::DuplicateVariantName) { fail_static(failure, context, site, index, 268, "同一变体名称不能重复"); }
    else if (msg == Msg::DuplicateTag) { fail_static(failure, context, site, index, 268, "带载荷变体的编号必须唯一，才能确定活动载荷"); }
    else if (msg == Msg::VariantTile) { fail_static(failure, context, site, index, 269, "tile是执行域借用，不能作为变体载荷"); }
    else if (msg == Msg::VariantOverflow) { fail_static(failure, context, site, index, 238, "变体布局超过u32字节地址范围"); }
    else if (msg == Msg::FieldOverflow) { fail_static(failure, context, site, index, 238, "记录布局超过 u32 字节地址范围"); }
    else { fail_static(failure, context, site, index, 238, "记录对齐后超过 u32 字节地址范围"); }
}

void fail_msg(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, Site site, u64 index, Msg msg) on cpu
    requires nonzero(failure) {
    if (u32(msg) <= u32(Msg::ResultOverflow)) { fail_msg_a(failure, context, site, index, msg); }
    else { fail_msg_b(failure, context, site, index, msg); }
}

void fail_buffer(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, Site site, u64 index, u32 code, inout MessageWriter out) on cpu
    requires nonzero(failure) {
    failure(context, site, index, code, NameBytes(out.data, out.length));
    free_bytes(out.data);
}

void fail_duplicate_field(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, u64 index, NameBytes field_name) on cpu
    requires nonzero(failure) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "重复字段 ");
    write_name(out, field_name);
    fail_buffer(failure, context, Site::Field, index, 34, out);
}

void fail_stride(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, u32 stride, u32 size, u32 alignment) on cpu
    requires nonzero(failure) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "记录 stride ");
    write_u64(out, u64(stride));
    write_text(out, " 必须容纳自然布局 ");
    write_u64(out, u64(size));
    write_text(out, " 且是对齐 ");
    write_u64(out, u64(alignment));
    write_text(out, " 的倍数");
    fail_buffer(failure, context, Site::Record, 0u64, 241, out);
}

void fail_record_arguments(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, NameBytes key, u64 expected, u64 actual) on cpu
    requires nonzero(failure) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "类型 ");
    write_name(out, key);
    write_text(out, " 需要 ");
    write_u64(out, expected);
    write_text(out, " 个类型及 const 实参，实际为 ");
    write_u64(out, actual);
    fail_buffer(failure, context, Site::Root, 0u64, 232, out);
}

void fail_family(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, u64 index, NameBytes actual_name, NameBytes parameter_name) on cpu
    requires nonzero(failure) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "类型 ");
    write_name(out, actual_name);
    write_text(out, " 不属于 ");
    write_name(out, parameter_name);
    write_text(out, " 的允许集合");
    fail_buffer(failure, context, Site::Root, index, 232, out);
}

void fail_record_domain(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, u64 index, u32 value, NameBytes parameter_name) on cpu
    requires nonzero(failure) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "记录 const 实参 ");
    write_u64(out, u64(value));
    write_text(out, " 不属于 ");
    write_name(out, parameter_name);
    write_text(out, " 的允许值域");
    fail_buffer(failure, context, Site::Root, index, 235, out);
}

void fail_release_payload(cfn<void,address,Site,u64,u32,NameBytes> failure, address context, NameBytes release_name, NameBytes expected_name, NameBytes payload_name) on cpu
    requires nonzero(failure) {
    MessageWriter out = MessageWriter(address(), 0u64, 0u64);
    write_text(out, "释放函数 ");
    write_name(out, release_name);
    write_text(out, " 需要 ");
    write_name(out, expected_name);
    write_text(out, "，实际拥有载荷为 ");
    write_name(out, payload_name);
    fail_buffer(failure, context, Site::Root, 0u64, 124, out);
}

bool word<const N:u32 in {3,4,9}>(NameBytes text, read array<u8,N> expected) on cpu {
    if (text.length != u64(N)) { return false; }
    for (index in 0..N) {
        if (unsafe_position<u8>(unsafe_address(address_bits(text.bytes)+u64(index))) != expected[index]) { return false; }
    }
    return true;
}
bool plain_void(Type value, bool canonical) on cpu {
    return value.arguments == 0u64 && value.flags == 0 && (!canonical || value.canonical == 0) && word(value.name,"void");
}
bool is_shape(Type value) on cpu {
    return address_bits(value.value) == 0u64 || (value.arguments == 0u64 && (value.flags & 7) == 0);
}

address node_address(SignatureNode source) on cpu {
    return unsafe_address(address_bits(source.storage.nodes)+source.offset);
}

address child_address(StorageView store, Slice rows, u64 index) on cpu {
    let nodes=address_bits(store.nodes);
    let offset=unsafe_position<u64>(unsafe_address(nodes+rows.offset+index*size_of<u64>()));
    return unsafe_address(nodes+offset);
}

NameBytes record_text(StorageView store, bootstrap.ast_storage::Text text) on cpu {
    let bytes=text.kind==0 ? store.source : store.text;
    return NameBytes(unsafe_address(address_bits(bytes)+text.range.start),text.range.end-text.range.start);
}

TypeState type_start(Type value,BuiltinKind kind) on cpu {
    let empty=SignatureNode(StorageView(address(),0u64,address(),0u64,address(),0u64),0u64);
    let no_name=NameBytes(address(),0u64);
    Cursor cursor=Cursor(value,kind,Stage::Start,0,0u64,value,empty,0,Count(0,0),Extent(0,0),no_name,no_name);
    return TypeState(cursor,OrderedTree(address(),0u64,0u64,0u64));
}

Extent larger_payload(Extent left, Extent right) on cpu {
    return Extent(left.size > right.size ? left.size : right.size,
        left.alignment > right.alignment ? left.alignment : right.alignment);
}

address member_storage(address state) on cpu {
    return address_of(unsafe_position<TypeState>(state).members);
}
void type_release(address state) on cpu {
    fact_tree_clear(member_storage(state));
}
struct Step { Query kind; Site site; Binding binding; u64 index; TypeSource source; };

Step request(Query kind,Site site,Binding binding,u64 index) on cpu {
    return Step(kind,site,binding,index,TypeSource(TypeRef(0u64),Span(0u64,0u64)));
}

Step bind_source(Binding binding,TypeRef node,Span span) on cpu {
    return Step(Query::Bind,Site::Root,binding,0u64,TypeSource(node,span));
}
void do_op(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    host.op(context, request);
}
bool op_flag(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    match(host.op(context, request)) {
        TypeOpResult::Flag(value) { return value != 0; }
        TypeOpResult::Unit() {}
        TypeOpResult::Bytes(unused) {}
        TypeOpResult::Type(unused) {}
        TypeOpResult::Extent(unused) {}
        TypeOpResult::Shape(unused) {}
        TypeOpResult::Facts(unused) {}
    }
    return false;
}
NameBytes op_bytes(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    match(host.op(context, request)) {
        TypeOpResult::Bytes(value) { return value; }
        TypeOpResult::Unit() {}
        TypeOpResult::Flag(unused) {}
        TypeOpResult::Type(unused) {}
        TypeOpResult::Extent(unused) {}
        TypeOpResult::Shape(unused) {}
        TypeOpResult::Facts(unused) {}
    }
    return NameBytes(address(), 0u64);
}
Type op_type(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    match(host.op(context, request)) {
        TypeOpResult::Type(value) { return value; }
        TypeOpResult::Unit() {}
        TypeOpResult::Flag(unused) {}
        TypeOpResult::Bytes(unused) {}
        TypeOpResult::Extent(unused) {}
        TypeOpResult::Shape(unused) {}
        TypeOpResult::Facts(unused) {}
    }
    return Type(address(), NameBytes(address(), 0u64), 0u64, 0, 0);
}
Extent op_extent(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    match(host.op(context, request)) {
        TypeOpResult::Extent(value) { return value; }
        TypeOpResult::Unit() {}
        TypeOpResult::Flag(unused) {}
        TypeOpResult::Bytes(unused) {}
        TypeOpResult::Type(unused) {}
        TypeOpResult::Shape(unused) {}
        TypeOpResult::Facts(unused) {}
    }
    return Extent(0, 0);
}
PhysicalShape op_shape(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    match(host.op(context, request)) {
        TypeOpResult::Shape(value) { return value; }
        TypeOpResult::Unit() {}
        TypeOpResult::Flag(unused) {}
        TypeOpResult::Bytes(unused) {}
        TypeOpResult::Type(unused) {}
        TypeOpResult::Extent(unused) {}
        TypeOpResult::Facts(unused) {}
    }
    return PhysicalShape(0, 0);
}
Facts op_facts(Host host, address context, TypeOp request) on cpu requires nonzero(host.op) {
    match(host.op(context, request)) {
        TypeOpResult::Facts(value) { return value; }
        TypeOpResult::Unit() {}
        TypeOpResult::Flag(unused) {}
        TypeOpResult::Bytes(unused) {}
        TypeOpResult::Type(unused) {}
        TypeOpResult::Extent(unused) {}
        TypeOpResult::Shape(unused) {}
    }
    return Facts(0, 0, 0u64, NameBytes(address(), 0u64));
}

Step complete(u32 wrap,Host host,address context,bool success) on cpu
    requires nonzero(host.op) {
    if(success&&wrap!=0){do_op(host,context,TypeOp::View());}
    return request(Query::Complete,Site::Root,Binding::Record,0u64);
}
Step step_record_fields(address state, inout Cursor cursor, Host host, address context, address active) on cpu
    requires nonzero(host.failure) requires nonzero(host.op) {
    let record=node_address(cursor.declaration);
    let store=cursor.declaration.storage;
    let fields=unsafe_position<RecordNode>(record).fields;
    while(true){
        if(cursor.stage==Stage::FieldItem){
            if(cursor.index<fields.count){
                let field=child_address(store,fields,cursor.index);
                let field_name=record_text(store,unsafe_position<FieldNode>(field).name);
                if(!enter_member(member_storage(state),MemberKey(MemberKind::Name,field_name,0))){
                    fail_duplicate_field(host.failure,context,cursor.index,field_name);
                    return complete(cursor.wrap,host,context,false);
                }
                cursor.stage=Stage::FieldBound;
                return bind_source(Binding::Record,unsafe_position<FieldNode>(field).ty,unsafe_position<FieldNode>(field).span);
            }
            let alignment=cursor.payload.alignment==0?1:cursor.payload.alignment;
            let size=natural_size(cursor.payload.size,alignment);
            if(size>4294967295u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::AlignedOverflow);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.payload=Extent(u32(size),alignment);
            if(unsafe_position<RecordNode>(record).stride.present!=0){cursor.stage=Stage::RecordStride;return request(Query::RecordStride,Site::Record,Binding::Record,0u64);}
            leave_type(active,TypeIdentity::Record,op_bytes(host,context,TypeOp::RecordIdentity()));
            do_op(host,context,TypeOp::UseRecord(cursor.payload));
            return complete(cursor.wrap,host,context,true);
        }
        if(cursor.stage==Stage::FieldBound){
            if((cursor.temporary.flags&1)!=0){
                cursor.temporary=op_type(host,context,TypeOp::DatasetField());cursor.stage=Stage::FieldCount;
                return request(Query::Reference,Site::Field,Binding::Record,cursor.index);
            }
            cursor.stage=Stage::FieldStore;return request(Query::Child,Site::Field,Binding::Record,cursor.index);
        }
        if(cursor.stage==Stage::FieldCount){cursor.stage=Stage::FieldReference;return request(Query::FieldCount,Site::Field,Binding::Record,cursor.index);}
        if(cursor.stage==Stage::FieldReference){do_op(host,context,TypeOp::ReferenceDataset(cursor.count));cursor.stage=Stage::FieldStore;}
        if(cursor.stage==Stage::FieldStore){
            let field=child_address(store,fields,cursor.index);
            let member=op_shape(host,context,TypeOp::CurrentShape());
            let alignment=cursor.payload.alignment==0?1:cursor.payload.alignment;
            let placement=place(cursor.payload.size,alignment,member.size,1<<member.alignment_order);
            if(placement.end>4294967295u64){
                fail_msg(host.failure,context,Site::Field,cursor.index,Msg::FieldOverflow);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.payload=Extent(u32(placement.end),placement.alignment);
            do_op(host,context,TypeOp::Field(NamedU32(record_text(store,unsafe_position<FieldNode>(field).name),u32(placement.offset))));
            cursor.index+=1u64;cursor.stage=Stage::FieldItem;
        }
        if(cursor.stage==Stage::RecordStride){
            let alignment=cursor.payload.alignment==0?1:cursor.payload.alignment;
            if(!accepts_stride(cursor.payload.size,alignment,cursor.scalar)){
                fail_stride(host.failure,context,cursor.scalar,cursor.payload.size,alignment);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.payload=Extent(cursor.scalar,alignment);
            leave_type(active,TypeIdentity::Record,op_bytes(host,context,TypeOp::RecordIdentity()));
            do_op(host,context,TypeOp::UseRecord(cursor.payload));
            return complete(cursor.wrap,host,context,true);
        }
    }
}

Step step_record_variants(address state, inout Cursor cursor, Host host, address context, address active) on cpu
    requires nonzero(host.failure) requires nonzero(host.op) {
    let record=node_address(cursor.declaration);
    let store=cursor.declaration.storage;
    let variants=unsafe_position<RecordNode>(record).variants;
    while(true){
        if(cursor.stage==Stage::RecordRepresentation){cursor.stage=Stage::RecordRepresentationReady;return request(Query::Child,Site::Record,Binding::Record,0u64);}
        if(cursor.stage==Stage::RecordRepresentationReady){
            Facts actual=op_facts(host,context,TypeOp::Facts());
            if(actual.numeric==0||actual.components!=1u64||actual.integer==0){
                fail_msg(host.failure,context,Site::Record,0u64,Msg::EnumScalar);
                return complete(cursor.wrap,host,context,false);
            }
            if(variants.count==0u64){do_op(host,context,TypeOp::SimpleEnum());leave_type(active,TypeIdentity::Record,op_bytes(host,context,TypeOp::RecordIdentity()));return complete(cursor.wrap,host,context,true);}
            if(!word(actual.name,"u32")&&!word(actual.name,"i32")){
                fail_msg(host.failure,context,Site::Record,0u64,Msg::VariantScalar);
                return complete(cursor.wrap,host,context,false);
            }
            do_op(host,context,TypeOp::BeginVariants());cursor.index=0u64;cursor.stage=Stage::VariantItem;
        }
        if(cursor.stage==Stage::VariantItem){
            if(cursor.index==variants.count){
                let layout = tagged_variant(cursor.payload.size,cursor.payload.alignment);
                if(layout.size>4294967295u64){
                    fail_msg(host.failure,context,Site::Record,0u64,Msg::VariantOverflow);
                    return complete(cursor.wrap,host,context,false);
                }
                do_op(host,context,TypeOp::VariantsDone(Extent(u32(layout.size),layout.alignment)));
                leave_type(active,TypeIdentity::Record,op_bytes(host,context,TypeOp::RecordIdentity()));
                return complete(cursor.wrap,host,context,true);
            }
            let variant=child_address(store,variants,cursor.index);
            if(!enter_member(member_storage(state),MemberKey(MemberKind::Name,record_text(store,unsafe_position<VariantNode>(variant).name),0))){
                fail_msg(host.failure,context,Site::Variant,cursor.index,Msg::DuplicateVariantName);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::VariantTagged;return request(Query::VariantTag,Site::Variant,Binding::Record,cursor.index);
        }
        if(cursor.stage==Stage::VariantTagged){
            if(!enter_member(member_storage(state),MemberKey(MemberKind::Tag,NameBytes(address(),0u64),cursor.scalar))){
                fail_msg(host.failure,context,Site::Variant,cursor.index,Msg::DuplicateTag);
                return complete(cursor.wrap,host,context,false);
            }
            let variant=child_address(store,variants,cursor.index);
            cursor.stage=Stage::VariantPayload;
            return bind_source(Binding::Record,unsafe_position<VariantNode>(variant).payload,unsafe_position<VariantNode>(variant).span);
        }
        if(cursor.stage==Stage::VariantPayload){
            if((cursor.temporary.flags&4)!=0){
                fail_msg(host.failure,context,Site::Variant,cursor.index,Msg::VariantTile);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::VariantAfterChild;
            if(plain_void(cursor.temporary,true)){do_op(host,context,TypeOp::Unit());continue;}
            return request(Query::Child,Site::Variant,Binding::Record,cursor.index);
        }
        if(cursor.stage==Stage::VariantAfterChild){
            cursor.stage=Stage::VariantStore;
            if((cursor.temporary.flags&1)!=0){
                if(op_flag(host,context,TypeOp::Views())){
                    fail_msg(host.failure,context,Site::Variant,cursor.index,Msg::DatasetView);
                    return complete(cursor.wrap,host,context,false);
                }
                return request(Query::Dataset,Site::Variant,Binding::Record,cursor.index);
            }
        }
        if(cursor.stage==Stage::VariantStore){
            let variant=child_address(store,variants,cursor.index);
            let payload = op_extent(host,context,TypeOp::Variant(NamedU32(record_text(store,unsafe_position<VariantNode>(variant).name),cursor.scalar)));
            cursor.payload=larger_payload(cursor.payload,payload);
            cursor.index+=1u64;cursor.stage=Stage::VariantItem;
        }
    }
}

Step step_record(address state, inout Cursor cursor, Host host, address context, address active, bool starting) on cpu
    requires nonzero(host.failure) requires nonzero(host.op) {
    if(starting){
        if(!op_flag(host,context,TypeOp::Record(address_of(cursor.declaration)))){return complete(cursor.wrap,host,context,false);}
        cursor.index=0u64;cursor.stage=Stage::RecordTypeItem;
    }
    let record=node_address(cursor.declaration);
    let store=cursor.declaration.storage;
    let types=unsafe_position<RecordNode>(record).types;
    let values=unsafe_position<RecordNode>(record).values;
    if(starting&&types.count+values.count!=cursor.value.arguments){
        fail_record_arguments(host.failure,context,op_bytes(host,context,TypeOp::RecordIdentity()),types.count+values.count,cursor.value.arguments);
        return complete(cursor.wrap,host,context,false);
    }
    if (u32(cursor.stage) >= u32(Stage::FieldItem)) {
        return step_record_fields(state, cursor, host, context, active);
    }
    if (u32(cursor.stage) >= u32(Stage::RecordRepresentation)) {
        return step_record_variants(state, cursor, host, context, active);
    }
    while(true){
        if(cursor.stage==Stage::RecordTypeItem){
            if(cursor.index==types.count){cursor.index=0u64;cursor.stage=Stage::RecordConstItem;continue;}
            cursor.temporary=op_type(host,context,TypeOp::Argument(cursor.index));
            if(address_bits(cursor.temporary.value)==0u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::RecordType);
                return complete(cursor.wrap,host,context,false);
            }
            if((cursor.temporary.flags&4)!=0){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::RecordTile);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::RecordTypeAfterChild;
            if(plain_void(cursor.temporary,true)){do_op(host,context,TypeOp::Unit());continue;}
            return request(Query::Child,Site::Root,Binding::Record,0u64);
        }
        if(cursor.stage==Stage::RecordTypeAfterChild){
            cursor.stage=Stage::RecordTypeFamily;
            if((cursor.temporary.flags&1)!=0){
                if(op_flag(host,context,TypeOp::Views())){
                    fail_msg(host.failure,context,Site::Root,0u64,Msg::DatasetView);
                    return complete(cursor.wrap,host,context,false);
                }
                return request(Query::Dataset,Site::Root,Binding::Record,0u64);
            }
        }
        if(cursor.stage==Stage::RecordTypeFamily){cursor.stage=Stage::RecordTypeAccepted;return request(Query::Family,Site::Root,Binding::Record,cursor.index);}
        if(cursor.stage==Stage::RecordTypeAccepted){
            let parameter=child_address(store,types,cursor.index);
            let parameter_name=record_text(store,unsafe_position<TypeParameterNode>(parameter).name);
            if(cursor.scalar==0){
                fail_family(host.failure,context,cursor.index,op_facts(host,context,TypeOp::Facts()).name,parameter_name);
                return complete(cursor.wrap,host,context,false);
            }
            do_op(host,context,TypeOp::TypeArgument(parameter_name));
            cursor.index+=1u64;cursor.stage=Stage::RecordTypeItem;
        }
        if(cursor.stage==Stage::RecordConstItem){
            if(cursor.index<values.count){
                Type argument=op_type(host,context,TypeOp::Argument(types.count+cursor.index));
                if(!is_shape(argument)){
                    fail_msg(host.failure,context,Site::Root,0u64,Msg::RecordValue);
                    return complete(cursor.wrap,host,context,false);
                }
                cursor.stage=Stage::RecordConstStore;return request(Query::ShapeArgument,Site::Root,Binding::Record,types.count+cursor.index);
            }
            do_op(host,context,TypeOp::ArgumentsDone());
            if(!enter_type(active,TypeIdentity::Record,op_bytes(host,context,TypeOp::RecordIdentity()))){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::RecordCycle);
                return complete(cursor.wrap,host,context,false);
            }
            let representation=unsafe_position<RecordNode>(record).enumeration;
            if(representation.present!=0){
                cursor.stage=Stage::RecordRepresentation;
                return bind_source(Binding::Record,representation.value,unsafe_position<RecordNode>(record).span);
            }
            do_op(host,context,TypeOp::BeginRecord());
            cursor.payload=Extent(0,1);
            cursor.index=0u64;
            cursor.stage=Stage::FieldItem;
            return step_record_fields(state, cursor, host, context, active);
        }
        if(cursor.stage==Stage::RecordConstStore){
            let parameter=child_address(store,values,cursor.index);
            let parameter_name=record_text(store,unsafe_position<ValueParameterNode>(parameter).name);
            if(!accepts_const(store.nodes,unsafe_position<ValueParameterNode>(parameter).choices,cursor.scalar)){
                fail_record_domain(host.failure,context,cursor.index,cursor.scalar,parameter_name);
                return complete(cursor.wrap,host,context,false);
            }
            do_op(host,context,TypeOp::ConstArgument(NamedU32(parameter_name,cursor.scalar)));cursor.index+=1u64;cursor.stage=Stage::RecordConstItem;
        }
    }
}

Step type_step(address state,inout Cursor cursor,Host host,address context,address active) on cpu
    requires nonzero(host.failure) requires nonzero(host.op) {
    bool starting=cursor.stage==Stage::Start;
    if(starting){
        Type value=cursor.value;
        if((value.flags&16)!=0&&cursor.kind!=BuiltinKind::CFunction){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::Contracts);
            return complete(cursor.wrap,host,context,false);
        }
        if((value.flags&2)!=0){
            cursor.wrap=1;
            value.flags&=~2;
            cursor.value.flags=value.flags;
        }
        if(cursor.kind==BuiltinKind::CFunction&&(value.flags&7)==0){
            cursor.stage=Stage::FunctionDone;return request(Query::Function,Site::Root,Binding::Record,0u64);
        }
        if(word(value.name,"texture2d")||word(value.name,"texture3d")){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::Texture);
            return complete(cursor.wrap,host,context,false);
        }
        if(cursor.kind==BuiltinKind::Void){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::Void);
            return complete(cursor.wrap,host,context,false);
        }
        if(cursor.kind==BuiltinKind::Never){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::Never);
            return complete(cursor.wrap,host,context,false);
        }
        if((value.flags&4)!=0){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::Tile);
            return complete(cursor.wrap,host,context,false);
        }
        if(cursor.kind==BuiltinKind::Numeric||cursor.kind==BuiltinKind::Address||cursor.kind==BuiltinKind::Handle||cursor.kind==BuiltinKind::RayHit){
            if(value.arguments!=0u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::BuiltinArguments);
                return complete(cursor.wrap,host,context,false);
            }
            do_op(host,context,TypeOp::Builtin());return complete(cursor.wrap,host,context,true);
        }
    }
    if(cursor.stage==Stage::FunctionDone){return complete(cursor.wrap,host,context,true);}

    // The kind is fixed while World answers this cursor's requests.
    if(cursor.kind==BuiltinKind::Task||cursor.kind==BuiltinKind::TaskStartError){
        if(starting){
            Type value=cursor.value;
            if(value.arguments!=1u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::TaskArguments);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.temporary=op_type(host,context,TypeOp::Argument(0u64));
            if(address_bits(cursor.temporary.value)==0u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::TaskArguments);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::TaskAfterChild;
            if(cursor.kind==BuiltinKind::Task&&plain_void(cursor.temporary,false)){
                do_op(host,context,TypeOp::Unit());
            }else{
                return request(Query::Child,Site::Root,Binding::Record,0u64);
            }
        }
        if(cursor.stage==Stage::TaskAfterChild){
            cursor.stage=Stage::TaskBuild;
            if((cursor.temporary.flags&1)!=0){return request(Query::Dataset,Site::Root,Binding::Record,0u64);}
        }
        if(!op_flag(host,context,TypeOp::Task(cursor.kind==BuiltinKind::TaskStartError?1:0))){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::TaskOverflow);
            return complete(cursor.wrap,host,context,false);
        }
        return complete(cursor.wrap,host,context,true);
    }

    if(cursor.kind==BuiltinKind::Owned){
        if(starting){
            Type value=cursor.value;
            if(value.arguments!=2u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::OwnedArguments);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.temporary=op_type(host,context,TypeOp::Argument(0u64));
            Type release=op_type(host,context,TypeOp::Argument(1u64));
            if(address_bits(cursor.temporary.value)==0u64||address_bits(release.value)==0u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::OwnedArguments);
                return complete(cursor.wrap,host,context,false);
            }
            if((release.flags&7)!=0||release.arguments!=0u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ReleaseForm);
                return complete(cursor.wrap,host,context,false);
            }
            let release_name=op_bytes(host,context,TypeOp::Cleanup(CleanupArgs(release,address_of(cursor.declaration))));
            if(address_bits(release_name.bytes)==0u64){return complete(cursor.wrap,host,context,false);}
            cursor.release_name=release_name;
            let function=node_address(cursor.declaration);
            let parameters=unsafe_position<FunctionNode>(function).params;
            if(unsafe_position<FunctionNode>(function).kind!=0||unsafe_position<FunctionNode>(function).target!=1
                ||parameters.count!=1u64||unsafe_position<ParamNode>(child_address(cursor.declaration.storage,parameters,0u64)).access!=0){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ReleaseShape);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::OwnedAfterChild;return request(Query::Child,Site::Root,Binding::Record,0u64);
        }
        if(cursor.stage==Stage::OwnedAfterChild){
            cursor.stage=Stage::OwnedSave;
            if((cursor.temporary.flags&1)!=0){
                if(op_flag(host,context,TypeOp::Views())){
                    fail_msg(host.failure,context,Site::Root,0u64,Msg::DatasetView);
                    return complete(cursor.wrap,host,context,false);
                }
                return request(Query::Dataset,Site::Root,Binding::Record,0u64);
            }
        }
        if(cursor.stage==Stage::OwnedSave){
            cursor.payload_name=op_bytes(host,context,TypeOp::Owner());
            if(!enter_type(active,TypeIdentity::Cleanup,op_bytes(host,context,TypeOp::CleanupIdentity()))){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::OwnedCycle);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::OwnedBindResult;return request(Query::SpecializeCleanup,Site::Root,Binding::Record,0u64);
        }
        if(cursor.stage==Stage::OwnedBindResult){
            let function=node_address(cursor.declaration);
            cursor.stage=Stage::OwnedCheckResult;
            return bind_source(Binding::Cleanup,unsafe_position<FunctionNode>(function).result,unsafe_position<FunctionNode>(function).span);
        }
        if(cursor.stage==Stage::OwnedCheckResult){
            if(!plain_void(cursor.temporary,true)){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ReleaseResult);
                return complete(cursor.wrap,host,context,false);
            }
            let function=node_address(cursor.declaration);
            let parameter=child_address(cursor.declaration.storage,unsafe_position<FunctionNode>(function).params,0u64);
            cursor.stage=Stage::OwnedParameter;
            return bind_source(Binding::Cleanup,unsafe_position<ParamNode>(parameter).ty,unsafe_position<ParamNode>(parameter).span);
        }
        if(cursor.stage==Stage::OwnedParameter){
            cursor.stage=Stage::OwnedAfterParameter;return request(Query::Child,Site::CleanupParameter,Binding::Record,0u64);
        }
        if(cursor.stage==Stage::OwnedAfterParameter){
            cursor.stage=Stage::OwnedFinish;
            if((cursor.temporary.flags&1)!=0){return request(Query::Dataset,Site::CleanupParameter,Binding::Record,0u64);}
        }
        leave_type(active,TypeIdentity::Cleanup,op_bytes(host,context,TypeOp::CleanupIdentity()));
        if(!op_flag(host,context,TypeOp::OwnerMatches())){
            fail_release_payload(host.failure,context,cursor.release_name,op_facts(host,context,TypeOp::Facts()).name,cursor.payload_name);
            return complete(cursor.wrap,host,context,false);
        }
        do_op(host,context,TypeOp::UseOwner());return complete(cursor.wrap,host,context,true);
    }

    if(cursor.kind==BuiltinKind::Result){
        if(starting){
            Type value=cursor.value;
            if(value.arguments!=2u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ResultArguments);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.index=0u64;cursor.stage=Stage::ResultItem;
        }
        while(true){
            if(cursor.stage==Stage::ResultItem){
                if(cursor.index==2u64){
                    let layout=tagged_variant(cursor.payload.size,cursor.payload.alignment);
                    if(layout.size>4294967295u64){
                        fail_msg(host.failure,context,Site::Root,0u64,Msg::ResultOverflow);
                        return complete(cursor.wrap,host,context,false);
                    }
                    do_op(host,context,TypeOp::Result(Extent(u32(layout.size),layout.alignment)));
                    return complete(cursor.wrap,host,context,true);
                }
                cursor.temporary=op_type(host,context,TypeOp::Argument(cursor.index));
                if(address_bits(cursor.temporary.value)==0u64){
                    fail_msg(host.failure,context,Site::Root,0u64,Msg::ResultType);
                    return complete(cursor.wrap,host,context,false);
                }
                if((cursor.temporary.flags&4)!=0){
                    fail_msg(host.failure,context,Site::Root,0u64,Msg::ResultTile);
                    return complete(cursor.wrap,host,context,false);
                }
                cursor.stage=Stage::ResultAfterChild;
                if(plain_void(cursor.temporary,true)){do_op(host,context,TypeOp::Unit());continue;}
                return request(Query::Child,Site::Root,Binding::Record,0u64);
            }
            if(cursor.stage==Stage::ResultAfterChild){
                cursor.stage=Stage::ResultSave;
                if((cursor.temporary.flags&1)!=0){
                    if(op_flag(host,context,TypeOp::Views())){
                        fail_msg(host.failure,context,Site::Root,0u64,Msg::DatasetViewSpaced);
                        return complete(cursor.wrap,host,context,false);
                    }
                    return request(Query::Dataset,Site::Root,Binding::Record,0u64);
                }
            }
            if(cursor.stage==Stage::ResultSave){
                cursor.payload=larger_payload(cursor.payload,op_extent(host,context,TypeOp::SavePayload()));
                cursor.index+=1u64;cursor.stage=Stage::ResultItem;
            }
        }
    }

    if(cursor.kind==BuiltinKind::Array){
        if(starting){
            Type value=cursor.value;
            if(value.arguments!=2u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ArrayArguments);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.temporary=op_type(host,context,TypeOp::Argument(0u64));
            if(address_bits(cursor.temporary.value)==0u64){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ArrayType);
                return complete(cursor.wrap,host,context,false);
            }
            if((cursor.temporary.flags&4)!=0){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ArrayTile);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::ArrayAfterChild;return request(Query::Child,Site::Root,Binding::Record,0u64);
        }
        if(cursor.stage==Stage::ArrayAfterChild){
            cursor.stage=Stage::ArrayCount;
            if((cursor.temporary.flags&1)!=0){
                if(op_flag(host,context,TypeOp::Views())){
                    fail_static(host.failure,context,Site::Root,0u64,33,"dataset 元素不能保存view借用");
                    return complete(cursor.wrap,host,context,false);
                }
                return request(Query::Dataset,Site::Root,Binding::Record,0u64);
            }
        }
        if(cursor.stage==Stage::ArrayCount){
            Type length=op_type(host,context,TypeOp::Argument(1u64));
            if(!is_shape(length)){
                fail_msg(host.failure,context,Site::Root,0u64,Msg::ArrayLength);
                return complete(cursor.wrap,host,context,false);
            }
            cursor.stage=Stage::ArrayBuild;return request(Query::ShapeArgument,Site::Root,Binding::Record,1u64);
        }
        let shape=op_shape(host,context,TypeOp::CurrentShape());
        let alignment=1<<shape.alignment_order;
        let layout=fixed_array(shape.size,alignment,cursor.scalar);
        if(layout.size>4294967295u64){
            fail_msg(host.failure,context,Site::Root,0u64,Msg::ArrayOverflow);
            return complete(cursor.wrap,host,context,false);
        }
        do_op(host,context,TypeOp::Array(ArrayArgs(cursor.scalar,Extent(u32(layout.size),alignment))));
        return complete(cursor.wrap,host,context,true);
    }

    return step_record(state, cursor, host, context, active, starting);
}

void resume_type(address state,TypeReply reply) on cpu {
    match(reply){
        TypeReply::Unit(){}
        TypeReply::Bound(value){unsafe_position<TypeState>(state).cursor.temporary=value;}
        TypeReply::Scalar(value){unsafe_position<TypeState>(state).cursor.scalar=value;}
        TypeReply::Extent(value){unsafe_position<TypeState>(state).cursor.count=value;}
    }
}

address type_frame_top(read TraversalStack frames,u64 stride) on cpu {
    return stack_slot(frames.records,frames.length-1u64,stride);
}

address type_frame_data(address frame,u64 offset) on cpu {
    return unsafe_address(address_bits(frame)+offset);
}

u32 frame_padding(u64 bytes,u32 alignment) on cpu requires nonzero(alignment) {
    return (alignment-u32(bytes%u64(alignment)))%alignment;
}

extern "C" RootFrame type_frame_root(inout TraversalStack frames,FrameShape shape,FrameInput input) on cpu
    requires nonzero(shape.alignment) {
    let state_bytes=size_of<TypeState>();
    let state_alignment=u32(align_of<TypeState>());
    let alignment=shape.alignment>state_alignment?shape.alignment:state_alignment;
    let data=state_bytes+u64(frame_padding(state_bytes,shape.alignment));
    let end=data+u64(shape.bytes);
    let stride=end+u64(frame_padding(end,alignment));
    let root=traversal_append(frames,stride);
    unsafe_position<TypeState>(root)=type_start(input.value,input.kind);
    return RootFrame(type_frame_data(root,data),FrameLayout(stride,data));
}

extern "C" void type_frames_drop(inout TraversalStack frames,FrameLayout layout,cfn<void,address> release) on cpu
    requires nonzero(release) {
    while(frames.length!=0u64){
        let frame=traversal_pop(frames,layout.stride);
        type_release(frame);
        release(type_frame_data(frame,layout.data));
    }
    traversal_stack_drop(frames);
}

extern "C" bool type_advance(inout TraversalStack frames,FrameHost frame_host,Host host,TypeReply reply,address pending) on cpu
    requires nonzero(frame_host.layout.stride) requires nonzero(frame_host.child) requires nonzero(frame_host.finish)
    requires nonzero(host.failure) requires nonzero(host.op) {
    let stride=frame_host.layout.stride;
    let data=frame_host.layout.data;
    resume_type(type_frame_top(frames,stride),reply);
    while(true){
        let frame=type_frame_top(frames,stride);
        let context=type_frame_data(frame,data);
        Step next=type_step(frame,unsafe_position<TypeState>(frame).cursor,host,context,frame_host.active);
        if(next.kind==Query::Child){
            let temporary=unsafe_position<TypeState>(frame).cursor.temporary;
            let parent_index=frames.length-1u64;
            let child=traversal_append(frames,stride);
            let parent=stack_slot(frames.records,parent_index,stride);
            let input=frame_host.child(type_frame_data(parent,data),type_frame_data(child,data),temporary,next.site,next.index);
            unsafe_position<TypeState>(child)=type_start(input.value,input.kind);
        }else if(next.kind==Query::Complete){
            let complete=traversal_pop(frames,stride);
            let parent=frames.length==0u64?address():type_frame_data(type_frame_top(frames,stride),data);
            type_release(complete);
            if(frame_host.finish(type_frame_data(complete,data),parent,frame_host.result)==0){return false;}
        }else{
            let temporary=unsafe_position<TypeState>(frame).cursor.temporary;
            unsafe_position<Request>(pending)=Request(next.kind,next.site,next.binding,next.index,temporary,next.source,context);
            return true;
        }
    }
}
