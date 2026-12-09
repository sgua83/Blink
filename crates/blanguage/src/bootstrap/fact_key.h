module bootstrap.fact_key;
import codec.builtin_type;
import bootstrap.scalar_values;

enum IdentityKind:u32 { Register=0; DataLength=1; TileLength=2; ParameterContent=3; ResourceParameter=4; ParameterStorage=5; ElementComponent=6; ElementParent=7; ElementIndex=8; DatasetContent=9; MemoryValue=10; LoopValue=11; TaskResult=12; TaskCompletion=13; TaskWorkCompletion=14; TaskControl=15; TaskReturnSource=16; };
enum OperandKind:u32 { Value=0; Constant=1; };
enum ComparisonKind:u32 { Equal=0; NotEqual=1; Less=2; Greater=3; LessEqual=4; GreaterEqual=5; };
enum DomainKind:u32 { Data=0; Fixed=1; Tile=2; DataLength=3; TileLength=4; View=5; ViewLength=6; ApplicationData=7; ApplicationLength=8; Upper=9; Lower=10; Room=11; Sum=12; Offset=13; Shifted=14; Computed=15; CommonRange=16; KnownBits=17; Floating=18; };
enum FactKind:u32 { Equal=0; Index=1; Minimum=2; Maximum=3; NonZero=4; Boolean=5; Below=6; Outside=7; Zero=8; NotEqual=9; Predicate=10; };
struct NumericIdentity { IdentityKind kind; u64 first; u64 second; u64 third; };
struct NumericOperand { OperandKind kind; NumericIdentity identity; BuiltinScalar scalar; u64 bits; };
struct InternalScalar { u32 kind; u32 width; u64 mask; u64 bias; };
struct InternalOperand { address identity; u64 bits; address scalar; u32 is_constant; };
struct InternalPredicate { address scalar; BinaryOperation operation; InternalOperand left; InternalOperand right; };

struct NumericPredicate { ComparisonKind operation; BuiltinScalar scalar; NumericOperand left; NumericOperand right; };
struct FactView { u32 present; FactKind kind; address first; address second; address payload; address scalar; u64 value; u64 mask; u32 flag; u32 fixed; };

struct FactKey { array<u64,18> words; };
struct IndexDomainKey { array<u64,13> words; };

u64 identity_words(u32 tag) on cpu;
extern "C" i32 order_identity(address left, address right) on cpu;
extern "C" i32 order_domain(address left, address right) on cpu;
extern "C" address rename_index_domain(address source,address output,address context,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup);
extern "C" void rename_fact_key(address source,address output,address context,cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup);
u32 visit_fact_identities(address source,address context,u32 nested_domains,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept);
extern "C" u32 visit_domain_identities(address source,address context,cfn<u32,address,address> accept) on cpu
    requires nonzero(accept);
extern "C" i32 order_operand(address left, address right) on cpu;
extern "C" i32 order_selector(address left, address right) on cpu;
extern "C" i32 order_predicate(address left, address right) on cpu;
extern "C" i32 order_expression(address left, address right) on cpu;
extern "C" i32 order_floating(address left, address right) on cpu;
extern "C" i32 order_fact<const VIEW:u32>(address left,address right) on cpu;

// C layouts of the physical keys used at the Rust ABI.
struct IdentityKey { IdentityKind kind; u32 packed; u64 first; u64 second; u64 third; };
struct OperandKey { OperandKind kind; u8 scalar; u64 first; u64 second; u64 third; u64 fourth; };
struct PredicateKey { u8 operation; u8 scalar; OperandKey left; OperandKey right; };

IdentityKey make_key_identity(NumericIdentity source) on cpu;
OperandKey make_key_operand(NumericOperand source) on cpu;
PredicateKey make_key_predicate(NumericPredicate source) on cpu;

struct CommonRangeFields { address identity; address source; address targets; };
CommonRangeFields inspect_common_range(address domain) on cpu;
void write_scope_known_bits(address domain, u8 scalar, u64 mask, u64 value) on cpu;

struct IndexFields {u32 present;u32 kind;address original;address payload;address first;address second;u64 distance;};
enum IndexOutput:u32 {Original=0;Data=1;Tile=2;View=3;ApplicationData=4;Upper=5;Shifted=6;Sum=7;Offset=8;Room=9;};

struct DomainCastView { DomainKind kind; address low; address extended; u64 mask; u64 value; };
extern "C" DomainCastView inspect_domain_cast(address domain) on cpu;
extern "C" void write_common_range_cast(address domain, u8 low, u8 extended, u8 target) on cpu;
extern "C" void write_known_bits_cast(address domain, u8 target, u64 mask, u64 value) on cpu;

struct FactScalarView { u32 kind; u32 width; u64 mask; u64 bias; };
extern "C" BuiltinScalar fact_scalar_tag(address scalar) on cpu;
extern "C" FactScalarView inspect_fact_scalar(address scalar) on cpu;
extern "C" FactView read_fact_fields(address source) on cpu;
extern "C" FactView inspect_fact(address source) on cpu;
extern "C" FactView fact_bound(address identity, address scalar, u64 value, u32 minimum) on cpu;
extern "C" void materialize_fact(FactView source, address output) on cpu;
extern "C" FactView fact_numeric_alias(FactView input,u32 scalar_kind) on cpu;
extern "C" NumericIdentity capture_key_identity(address source) on cpu;
extern "C" NumericOperand capture_key_operand(address source) on cpu;
extern "C" NumericPredicate capture_key_predicate(address source) on cpu;

struct InternalUpper { address identity; u32 distance; u32 present; };
InternalUpper inspect_fact_upper(address source) on cpu;
void write_domain_bound(address output,DomainKind kind,address identity,u32 distance) on cpu;
void project_domain_lower(address output,address source) on cpu;
InternalUpper inspect_cast_upper(address key, u8 scalar) on cpu;
IndexDomainKey common_range_key(address origin,u8 scalar) on cpu;
IndexDomainKey floating_bound_key(address origin, u8 scalar, u64 lower, u64 upper,
    u64 scale, u64 offset, u64 reciprocal, bool upper_form) on cpu;
struct FloatingBoundView {
    address origin;
    address scalar;
    u64 lower;
    u64 upper;
    u64 scale;
    u64 offset;
    u64 reciprocal;
    u32 upper_form;
};
FloatingBoundView inspect_floating_bound(address key) on cpu;

extern "C" FactView ordered_fact_equal(FactView value,i32 order) on cpu;
extern "C" FactView complement_fact(FactView value,address unsigned32,i32 order) on cpu;
bool is_element_identity(address identity) on cpu;
address operand_identity(address operand) on cpu;
struct PredicateOperands { address left; address right; };
PredicateOperands predicate_operands(address predicate) on cpu;
struct CommonRangeView { address identity; u8 from; u8 low; u8 extended; u8 to; };
CommonRangeView inspect_common_range_view(address domain) on cpu;
IndexDomainKey common_range_cast_key(address origin, u8 from, u8 low, u8 extended, u8 to) on cpu;
struct ComputedDomainView { u32 is_selection; u8 operation; u8 scalar; address left; address right; address selector; };
ComputedDomainView inspect_computed_domain(address domain) on cpu;
struct SelectorKeyView { u32 kind; address operand; address base; u64 scale_low; u64 scale_high; u64 offset_low; u64 offset_high; };
SelectorKeyView inspect_selector_key(address selector) on cpu;
IndexDomainKey computed_binary_domain_key(u8 operation, u8 scalar, OperandKey left, OperandKey right) on cpu;
IndexDomainKey computed_selection_domain_key(u32 kind, OperandKey operand, address base,
    u64 scale_low, u64 scale_high, u64 offset_low, u64 offset_high) on cpu;
OperandKey value_operand_key(address identity) on cpu;
OperandKey constant_operand_key(u8 scalar, u64 bits) on cpu;
PredicateKey canonical_predicate_key(ComparisonKind op, BuiltinScalar scalar, OperandKey left, OperandKey right) on cpu;
bool map_simple_domain(address source, address output, address context, cfn<address,address,address> lookup) on cpu
    requires nonzero(lookup);
