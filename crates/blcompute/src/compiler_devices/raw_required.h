module raw_required;

struct Span { u32 start; u32 count; };
struct Graph {
    u32 root; Span nodes; Span roots;
    u32 state; u32 plans; u32 classes;
    Span arena; Span projection; u32 root_facts;
    Span environment;
};
struct Node { u32 left; u32 right; u32 kind; Span leaf; u32 users; };
struct Fact { u32 name; u32 another; u32 code;
    u32 mask_low; u32 mask_high; u32 value_low; u32 value_high; };
struct Code {
    u32 kind; u32 scalar; u32 flag; u32 low; u32 high;
    u32 operation; u32 left; u32 right;
};

struct Bag { u32 start; u32 count; u32 raw; };
struct Operation {
    Graph graph; Bag first; Bag second; u32 left_disjunction; u32 right_disjunction;
};
struct ScanLane { u32 count; u32 conflict; };
struct NodePlan {
    u32 export_start; u32 last_use; u32 facts_begin; u32 facts_limit;
    u32 class_begin; u32 projection_begin; u32 projection_limit;
};
struct GraphJob { u32 graph; u32 node; };
struct PhaseJob { u32 graph; u32 node; u32 kind; };
struct SideJob { u32 graph; u32 node; u32 side; };
struct Count { u32 value; };
struct LayerClock { u32 depth; u32 count; };
struct SideCount { u32 value; u32 work; };

void evaluate(read dataset<Graph> graphs, read dataset<Node> nodes,
              read dataset<Fact> atoms, read dataset<Code> codes, read dataset<u32> roots,
              read dataset<NodePlan> plans, read dataset<Span> layers, read dataset<GraphJob> jobs,
              read dataset<array<u32,0>> candidates, inout dataset<LayerClock,1> clock,
              atomic dataset<u32> work, atomic dataset<Fact> arena,
              inout dataset<PhaseJob> queue, inout dataset<Count,1> ready,
              inout dataset<SideJob> sides, inout dataset<SideCount,1> side_count,
              inout dataset<ScanLane> scans, atomic dataset<Fact> exported,
              read dataset<array<u32,0>> side_lanes, u32 lane_count) on compute;
