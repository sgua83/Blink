module bootstrap.aggregate_positions;
import bootstrap.ownership_position;

struct AggregateComponents { address data; usize count; };
struct AggregateChoice { AggregateComponents components; address clause; };
struct OwnedSelection {
    AggregateComponents targets;
    AggregateComponents owner;
    address scratch;
    PositionView positions;
};
struct OwnedSelectionHost {
    address context;
    cfn<u32,address,address> equal;
    cfn<void,address,AggregateChoice> emit;
};
struct AggregateCondition { address no; address yes; };
extern "C" address aggregate_index_clause(PositionIndex index, usize element) on cpu;
extern "C" AggregateCondition aggregate_index_condition(PositionIndex index, usize element) on cpu;
extern "C" u32 collect_owned_proof_choices(OwnedSelection input, OwnedSelectionHost host) on cpu
    requires nonzero(host.equal) requires nonzero(host.emit);
