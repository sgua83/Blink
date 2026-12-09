module bootstrap.condition_relation_expression;
import codec.scalar_ranges;
import bootstrap.integer_ranges;
import bootstrap.fact_key;

struct RelationRange {u32 present;IntegerWide lower;IntegerWide upper;};
struct RelationExpression {u32 present;u32 operation;address scalar;InternalOperand left;InternalOperand right;address definition;};
struct RelationBoundStore { address limits; address roots; };
struct RelationOperandInput { address facts; RelationBoundStore bounds; address memo; };

extern "C" RelationRange relation_value_bounds(RelationBoundStore store,address id,address scalar) on cpu;

enum RelationSelectorKind:u32 { Absent=0; Constant=1; Affine=2; Prefix=3; };
struct RelationSelector { RelationSelectorKind kind; u32 constant; IdentityKey source; IntegerWide scale; IntegerWide offset; };
extern "C" RelationSelector relation_selector(RelationOperandInput input,InternalOperand operand,address identity,bool normalize) on cpu;
extern "C" RelationSelector relation_selector_prefix(RelationOperandInput input,address selector) on cpu;
enum RelationEquality:u32 { Unknown=0; Unequal=1; Equal=2; };
extern "C" RelationEquality relation_selector_equality(RelationOperandInput input,address left,address right) on cpu;
extern "C" TileNonzeroBound tile_nonzero_bound(address facts,RelationBoundStore store,address index,u32 width,u32 maximum) on cpu;

bool relation_wide_equal(IntegerWide a,IntegerWide b) on cpu;
IntegerWide relation_zero() on cpu;
IntegerWide relation_number(InternalScalar scalar,u64 bits) on cpu;
InternalScalar relation_scalar_info(address scalar) on cpu;
address relation_root(RelationBoundStore store,address id) on cpu;
RelationRange relation_root_bounds(address limits,address root,address scalar,InternalScalar info) on cpu;
RelationRange relation_bounds(RelationBoundStore store,address id,address scalar,InternalScalar info) on cpu;
RelationExpression binary_relation_expression(address domain) on cpu;

struct RelationAffine { u32 present; u32 sourced; IdentityKey source; IntegerWide scale; IntegerWide offset; };
bool relation_wide_nonzero(IntegerWide a) on cpu;
IntegerWide relation_one() on cpu;
IntegerWide relation_minus_one() on cpu;
RelationRange relation_scalar_bounds(InternalScalar scalar) on cpu;
RelationAffine relation_symbol(address source,IntegerWide scale) on cpu;
RelationAffine relation_scaled(RelationAffine input,IntegerWide factor) on cpu;
bool same_relation_source(IdentityKey a, IdentityKey b) on cpu;
RelationAffine relation_plus(RelationAffine a,RelationAffine b) on cpu;
RelationRange relation_operand_range(RelationBoundStore store,InternalOperand operand,address scalar,InternalScalar info) on cpu;
RelationRange relation_interval(RelationBoundStore store,RelationAffine value,address scalar) on cpu;
RelationExpression read_relation_expression(address domain,address selection_scalar) on cpu;
RelationAffine relation_operand(RelationOperandInput input,InternalOperand operand,address scalar) on cpu;
RelationAffine evaluate_relation_expression(RelationOperandInput input,RelationExpression expression,address scalar) on cpu;
