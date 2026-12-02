module bootstrap.aggregate_proof;
import bootstrap.aggregate_positions;
import bootstrap.ownership_position;

struct ChoiceOriginInput { address origins; usize width; address choices; usize count; };
extern "C" void fill_choice_origins(ChoiceOriginInput input, address context,
    cfn<AggregateChoice,address,usize> choice, cfn<usize,address,usize> allocate) on cpu
    requires nonzero(choice) requires nonzero(allocate);

struct AggregateProofInput {
    address path;
    address choices;
    usize count;
    usize width;
    PositionIndex fixed;
    address scratch;
    AggregateComponents registers;
};
struct AggregateProofHost {
    cfn<AggregateChoice,address,usize> choice;
    cfn<address,address,AggregateComponents> project;
    cfn<address,address> facts;
    cfn<u32,address,address> refine;
    cfn<void,address,address> join;
};
extern "C" address select_aggregate_facts(address context, AggregateProofInput input, AggregateProofHost host) on cpu
    requires nonzero(host.choice) requires nonzero(host.project) requires nonzero(host.facts)
    requires nonzero(host.refine) requires nonzero(host.join);
