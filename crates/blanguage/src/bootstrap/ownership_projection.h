module bootstrap.ownership_projection;
import bootstrap.ast_storage;
import bootstrap.numeric_literal;
struct Source {address nodes;address source;address stored;ExprRef expression;};
struct Bytes {address data;u64 count;};
enum PlaceRootKind:u32 { Other=0; Named=1; Address=2; Temporary=3; };
struct PlaceRoot { Bytes name; PlaceRootKind kind; };
struct TypeInfo {
    address array;
    u64 length;
    u64 fields;
    u64 components;
    bool cleanup;
};
struct Field {Bytes name;u32 offset;address ty;};
struct Part {u32 offset;address ty;};
struct KnownIndex {u32 present;u32 value;};
struct Projection {address ty;Text root;u32 offset;};
struct OwnedType { address ty; bool requires_extraction; };
enum InitialPlace:u32 { Ready=0; Root=1; Child=2; RootShape=3; };
struct Host {
    cfn<address,address,Bytes> root;
    cfn<KnownIndex,address,Bytes> index;
    cfn<TypeInfo,address> ty;
    cfn<bool,address> owns;
    cfn<Field,address,u64> field;
    cfn<Part,address,u64> element;
    cfn<address,address,Bytes> selected_field;
    cfn<u32,address,u64> word;
    cfn<void,address,u64> push;
};
extern "C" Projection owned(Source source,address env,address path,Host host) on cpu
    requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty)
    requires nonzero(host.field) requires nonzero(host.element) requires nonzero(host.selected_field) requires nonzero(host.push);
extern "C" OwnedType owned_type(Source source,address env,bool extraction,Host host) on cpu
    requires nonzero(host.owns) requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty)
    requires nonzero(host.field) requires nonzero(host.element) requires nonzero(host.selected_field) requires nonzero(host.push);
extern "C" InitialPlace initial_loop_projection(Source source,address context,bool shape,Host host) on cpu
    requires nonzero(host.owns) requires nonzero(host.root) requires nonzero(host.index) requires nonzero(host.ty)
    requires nonzero(host.field) requires nonzero(host.element) requires nonzero(host.selected_field) requires nonzero(host.push);
extern "C" PlaceRoot place_root(Source source) on cpu;
enum LoopIndexBinding:u32 { Missing=0; Value=1; Stored=2; };
enum LoopIndexWrite:u32 { Unchanged()=0; External()=1; Memory(u32)=2; Position(Source)=3; };
struct LoopIndexLiteral { Text token; Literal literal; };
enum LoopIndexSelection:u32 { Missing()=0; Constant(u32)=1; Invalid(LoopIndexLiteral)=2; Bound()=3; Operand()=4; };
struct LoopIndexHost {
    address context;
    cfn<LoopIndexBinding,address,Bytes> bind;
    cfn<LoopIndexWrite,address,u64> write;
};
extern "C" LoopIndexSelection loop_index(Source source, bool preserve_value, LoopIndexHost host, u64 count) on cpu
    requires nonzero(host.bind) requires nonzero(host.write);
struct WriteProjectionIndex { ExprRef expression; ExprRef index; };
struct WriteProjectionMember { ExprRef expression; Text field; };
struct WriteProjectionAddress { ExprRef expression; Slice types; };
enum WriteProjectionStep:u32 { Member(WriteProjectionMember)=0; Index(WriteProjectionIndex)=1; };
enum WriteProjectionHead:u32 { Missing()=0; Name(Text)=1; Anchor(ExprRef)=2; Address(WriteProjectionAddress)=3; };
struct WriteProjectionHost {
    address context;
    cfn<bool,address,ExprRef,Optional<Text>> anchor;
    cfn<void,address,WriteProjectionStep> push;
};
extern "C" WriteProjectionHead write_projection_path(Source source, bool address_projection,
    WriteProjectionHost host) on cpu requires nonzero(host.anchor) requires nonzero(host.push);
extern "C" Part field_layout(address root,address fields,u64 count,Host host) on cpu
    requires nonzero(host.element);
extern "C" void components(address root,address selected,u32 offset,address output,Host host) on cpu
    requires nonzero(host.ty) requires nonzero(host.word) requires nonzero(host.push);

extern "C" Bytes static_function(Source source) on cpu;
extern "C" void path_components(address root,address fields,u64 count,address output,Host host) on cpu
    requires nonzero(host.element) requires nonzero(host.ty) requires nonzero(host.word)
    requires nonzero(host.push);

extern "C" void visit_path(address fields,u64 count,address context,cfn<bool,address,u64> select) on cpu
    requires nonzero(select);
