module bootstrap.contract_condition;
import bootstrap.scalar_fold;
import bootstrap.numeric_literal;

struct Bytes {address data;u64 count;};
struct Result {address value;u32 ok;};
struct TypeResult {address ty;u32 literal;u32 ok;};
// Constant nodes lend their actual native payload through left.
struct Node {u32 kind;u32 flag;Bytes text;address left;address right;};
struct Constant {address ty;address bits;u64 count;};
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
    cfn<Node,address> node;
    cfn<Constant,address> constant;
    cfn<u64,address,u64> broadcast_bit;
    cfn<TypeInfo,address> type_info;
    cfn<address,address> copy_node;
    cfn<address,address> copy_type;
    cfn<void,address> drop_node;
    cfn<void,address> drop_type;
    cfn<address,u32,u64> scalar_type;
    cfn<address,u64> bits;
    cfn<void,address,u64> push_bit;
    cfn<void,address> drop_bits;
    cfn<address,address,address,address> make_constant;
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
    cfn<address,address,u32> take_bound;
    cfn<void,address,u32,address> put_bound;
    cfn<Term,address,u32> term;
    cfn<Term,address,u32> take_term;
    cfn<void,address,u32,Term> put_term;
    cfn<address,address,u32> term_type;
    cfn<TypeResult,address,u32> typed;
    cfn<void,address,u32,TypeResult> put_type;
    cfn<void,address,u32> clear_type;
};
enum BindingNeed:u32 { Done=0; Child=1; Constant=2; };
enum IdentityNeed:u32 { Done=0; Child=1; Type=2; };
enum TypeNeed:u32 { Done=0; Child=1; Path=2; };
struct BindingCursor {address source;address request;Bytes constant_name;u32 stage;u32 is_public;};
struct QueryCursor {address source;address request;u32 stage;u32 slot;};

extern "C" BindingCursor bind_start(address value,u32 is_public) on cpu;

extern "C" QueryCursor identity_start(address value) on cpu;

extern "C" QueryCursor type_start(address value) on cpu;

extern "C" BindingNeed bind_step(address state,address context,Host host) on cpu
    requires nonzero(host.bits)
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
    requires nonzero(host.push_bit)
    requires nonzero(host.put_bound)
    requires nonzero(host.scalar_type)
    requires nonzero(host.take_bound)
    requires nonzero(host.type_info)
    requires nonzero(host.variant);

extern "C" IdentityNeed identity_step(address state,address context,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.bits)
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
    requires nonzero(host.push_bit)
    requires nonzero(host.put_term)
    requires nonzero(host.scalar_type)
    requires nonzero(host.take_term)
    requires nonzero(host.term)
    requires nonzero(host.term_type)
    requires nonzero(host.type_info)
    requires nonzero(host.unary_type);

extern "C" TypeNeed type_step(address state,address context,Host host) on cpu
    requires nonzero(host.binary_type)
    requires nonzero(host.clear_type)
    requires nonzero(host.constant)
    requires nonzero(host.copy_type)
    requires nonzero(host.drop_type)
    requires nonzero(host.fail)
    requires nonzero(host.node)
    requires nonzero(host.put_type)
    requires nonzero(host.same_type)
    requires nonzero(host.scalar_type)
    requires nonzero(host.typed)
    requires nonzero(host.unary_type);

extern "C" void input_names(address condition,address context,cfn<Node,address> inspect,
    cfn<void,address,Bytes> emit) on cpu requires nonzero(inspect) requires nonzero(emit);

struct PathStart {Bytes name;address base;address length;u32 kind;};
enum PathMode:u32 {Declaration=0;Type=1;Value=2;};
enum PathField:u32 {Member=0;Length=1;Variant=2;};
extern "C" PathStart path_start(address value,cfn<Node,address> inspect) on cpu requires nonzero(inspect);
extern "C" u32 path_fields(address value,address stop,PathMode mode,address context,cfn<Node,address> inspect,
    cfn<u32,address> layout,cfn<u32,address,PathField,Bytes> field) on cpu
    requires nonzero(inspect) requires nonzero(layout) requires nonzero(field);
extern "C" u32 output_root(Bytes value,Bytes name) on cpu;

struct LowerFrame {address value;u32 phase;};
enum LowerOperation:u32 { Number=0; Boolean=1; U32=2; Constant=3; Negative=4; SaveLeft=5; Unary=6; Binary=7; Bound=8; };
enum LowerNeed:u32 { End=0; Path=1; Logical=2; };
struct LowerRequest {LowerNeed need;address value;Bytes operation;};
struct LowerHost {
    cfn<Node,address> inspect;
    cfn<LowerFrame,address> frame;
    cfn<void,address,address> enter;
    cfn<void,address,u32> phase;
    cfn<u32,address> leave;
    cfn<u32,address,LowerOperation,Node> emit;
};
extern "C" LowerRequest lower_advance(address state,u32 value,LowerHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.frame) requires nonzero(host.enter)
    requires nonzero(host.phase) requires nonzero(host.leave) requires nonzero(host.emit);
