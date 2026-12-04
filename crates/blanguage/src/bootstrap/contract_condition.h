module bootstrap.contract_condition;
import bootstrap.scalar_fold;
import bootstrap.numeric_literal;
import codec.value_format;
import codec.value_wire;

struct Result {address value;u32 ok;};
struct TypeResult {address ty;u32 literal;u32 ok;};
struct Constant {address ty;address bits;u64 count;};
struct ConstantBits {address data;u64 count;};
struct TypeInfo {u32 scalar;u32 width;u32 is_array;u32 is_variant;u64 components;u64 length;};
struct Lookup {Bytes key;u32 found;u32 constant;u32 is_public;};
struct Variant {u32 found;u32 discriminant;};
struct Member {address ty;address indices;address owner;u64 count;u32 ok;};
struct BinaryRule {address ty;u32 kind;u32 scalar;u32 cast_left;u32 cast_right;u32 comparison;u32 operation;u32 ok;};
struct UnaryRule {u32 operation;u32 ok;};
// The original transient type/literal relation. Result nodes and types own the
// native values; original borrows the input for this synchronous traversal.
struct Term {address value;address original;address ty;u32 literal;u32 ok;};
struct Host {
    cfn<Condition,address> node;
    cfn<Constant,address> constant;
    cfn<u64,address,u64> broadcast_bit;
    cfn<TypeInfo,address> type_info;
    cfn<address,address> copy_node;
    cfn<address,address> copy_type;
    cfn<void,address> drop_node;
    cfn<void,address> drop_type;
    cfn<address,u32,u64> scalar_type;
    cfn<address,u64> allocate_bits;
    cfn<void,ConstantBits> drop_bits;
    cfn<address,address,ConstantBits,address> make_constant;
    cfn<address,address,Bytes> make_member;
    cfn<address,Bytes,address> make_unary;
    cfn<address,Bytes,address,address> make_binary;
    cfn<u32,address,Bytes> parameter;
    cfn<Lookup,address,Bytes> lookup;
    cfn<Variant,address,Bytes> variant;
    cfn<Member,address,address,Bytes> member;
    cfn<void,address> drop_indices;
    cfn<UnaryRule,address,Bytes,address> unary_type;
    cfn<BinaryRule,address,Bytes,address,u32,address,u32> binary_type;
    cfn<u32,address,address,address> same_type;
    cfn<void,address,u32,Bytes> fail;
};
struct SlotDrops { cfn<void,address> node; cfn<void,address> ty; };
struct TypeSlot { TypeResult value; u32 owned; };

extern "C" void put_bound(address slots, u32 index, address value, cfn<void,address> drop_node) on cpu
    requires nonzero(drop_node);
extern "C" address take_bound(address slots, u32 index) on cpu;
extern "C" void drop_bound_slots(address slots, cfn<void,address> drop_node) on cpu requires nonzero(drop_node);
extern "C" void put_term(address slots, u32 index, Term value, SlotDrops drops) on cpu
    requires nonzero(drops.node) requires nonzero(drops.ty);
extern "C" Term take_term(address slots, u32 index) on cpu;
extern "C" void put_type(address slots, u32 index, TypeSlot value, cfn<void,address> drop_type) on cpu
    requires nonzero(drop_type);
extern "C" TypeSlot take_type(address slots, u32 index) on cpu;
extern "C" void drop_query_slots(address slots, SlotDrops drops) on cpu
    requires nonzero(drops.node) requires nonzero(drops.ty);

enum BindingNeed:u32 { Done=0; Child=1; Constant=2; };
enum IdentityNeed:u32 { Done=0; Child=1; Type=2; };
enum TypeNeed:u32 { Done=0; Child=1; Path=2; };
struct BindingCursor {address source;address request;Bytes constant_name;u32 stage;u32 is_public;};
struct QueryCursor {address source;address request;u32 stage;u32 slot;};

extern "C" BindingCursor bind_start(address value,u32 is_public) on cpu;

extern "C" QueryCursor identity_start(address value) on cpu;

extern "C" QueryCursor type_start(address value) on cpu;

extern "C" BindingNeed bind_step(address state,address slots,address context,Host host) on cpu
    requires nonzero(host.allocate_bits)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_indices)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.lookup)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_member)
    requires nonzero(host.make_unary)
    requires nonzero(host.member)
    requires nonzero(host.node)
    requires nonzero(host.parameter)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.variant);

extern "C" IdentityNeed identity_step(address state,address slots,address context,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.allocate_bits)
    requires nonzero(host.broadcast_bit)
    requires nonzero(host.constant)
    requires nonzero(host.copy_node)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_bits)
    requires nonzero(host.drop_node)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.make_binary)
    requires nonzero(host.make_constant)
    requires nonzero(host.make_unary)
    requires nonzero(host.node)
    requires nonzero(host.scalar_type)
    requires nonzero(host.type_info)
    requires nonzero(host.unary_type);

extern "C" TypeNeed type_step(address state,address slots,address context,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.constant)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.node)
    requires nonzero(host.same_type)
    requires nonzero(host.scalar_type)
    requires nonzero(host.unary_type);

extern "C" void input_names(address condition,address context,cfn<Condition,address> inspect,
    cfn<void,address,Bytes> emit) on cpu requires nonzero(inspect) requires nonzero(emit);

struct PathStart {Bytes name;address base;address length;u32 kind;};
enum PathMode:u32 {Declaration=0;Type=1;Value=2;};
enum PathField:u32 {Member=0;Length=1;Variant=2;};
enum PathValueKind:u32 {Snapshot=0;CapturedLength=1;Constant=2;MissingInput=3;UnknownName=4;PrivateConstant=5;};
struct PathValueRoot {address value;Bytes key;PathValueKind kind;};
struct PathValueHost {
    cfn<address,address,Bytes,u32> input;
    cfn<u32,address,Bytes> parameter;
    cfn<Lookup,address,Bytes> lookup;
};
extern "C" PathValueRoot path_value_root(PathStart path,address returned,u32 is_public,address context,PathValueHost host) on cpu
    requires nonzero(host.input) requires nonzero(host.parameter) requires nonzero(host.lookup);
extern "C" PathStart path_start(address value,cfn<Condition,address> inspect) on cpu requires nonzero(inspect);
extern "C" u32 path_fields(address value,address stop,PathMode mode,address context,cfn<Condition,address> inspect,
    cfn<u32,address> layout,cfn<u32,address,PathField,Bytes> field) on cpu
    requires nonzero(inspect) requires nonzero(layout) requires nonzero(field);
extern "C" u32 output_root(Bytes value,Bytes name) on cpu;

enum LowerPhase:u32 { Enter=0; Resume=1; Unary=2; Left=3; Right=4; };
struct LowerFrame {address value;LowerPhase phase;};
struct LowerStack {address frames;u64 count;u64 capacity;};
enum LowerOperation:u32 { Number=0; Boolean=1; U32=2; Constant=3; Negative=4; SaveLeft=5; Unary=6; Binary=7; Bound=8; };
enum LowerNeed:u32 { End=0; Path=1; Logical=2; };
struct LowerRequest {LowerNeed need;address value;Bytes operation;};
struct LowerHost {
    cfn<Condition,address> inspect;
    cfn<address,address,u64> reserve;
    cfn<void,address> drop_left;
    cfn<u32,address,address,LowerOperation,Condition> emit;
    address storage;
    u64 stride;
};
extern "C" LowerRequest lower_advance(address stack,address context,address root,u32 value,LowerHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.reserve) requires nonzero(host.drop_left)
    requires nonzero(host.emit);
extern "C" void lower_drop(address stack,u64 stride,cfn<void,address> drop_left) on cpu
    requires nonzero(drop_left);

struct GuardDeclaration { Bytes target; u32 present; };
struct GuardProjection { address previous; address selected; usize count; u32 ok; };
struct GuardSelection {
    cfn<GuardDeclaration,address> next;
    cfn<address,address> whole;
    cfn<GuardProjection,address,Bytes> member;
    cfn<void,address> finish;
};
extern "C" u32 select_guard_clauses(Bytes root,usize width,address context,GuardSelection host) on cpu
    requires nonzero(host.next) requires nonzero(host.whole)
    requires nonzero(host.member) requires nonzero(host.finish);
