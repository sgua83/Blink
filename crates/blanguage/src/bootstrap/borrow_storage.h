module bootstrap.borrow_storage;
import bootstrap.ordered_tree;

struct BorrowEdgeGroup { address tree; usize stride; usize condition; };
extern "C" void clone_borrow_edge_tree(BorrowEdgeGroup source,address output,cfn<void,address,address> key) on cpu;
extern "C" void release_borrow_edge_payload(address edge,usize condition,cfn<void,address> key) on cpu;
extern "C" address take_borrow_edge(BorrowEdgeGroup group,address edge,cfn<void,address> key) on cpu
    requires nonzero(group.stride);
extern "C" void release_borrow_edge_tree(BorrowEdgeGroup group,cfn<void,address> key) on cpu;
extern "C" void release_borrow_edge_tail(BorrowEdgeGroup group,address cursor,cfn<void,address> key) on cpu;

enum BorrowEdgeMode : u32 { Union=0; Canonical=1; Normalized=2; };
struct BorrowEdgeClauses {
    cfn<address,address,address> both;
    cfn<address,address,address> either;
    cfn<address,address> canonical;
    cfn<address,address,address> normalized;
};
struct BorrowEdgeMerge {
    BorrowEdgeClauses clauses;
    cfn<i32,address,address> compare;
    cfn<void,address,address> key;
    address normal;
};

extern "C" u32 merge_borrow_edge(BorrowEdgeGroup group,address key,address when,BorrowEdgeMode mode,BorrowEdgeMerge host) on cpu
    requires nonzero(group.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized);
struct BorrowContractSpan { address data; usize stride; usize count; };
struct BorrowContractSource {
    address origin;
    address relation;
    address first;
    address second;
    array<BorrowContractSpan,3> children;
};
struct BorrowContractHost {
    cfn<address,address> sources;
    cfn<BorrowContractSource,address> project;
    cfn<void,address,address> origin;
    cfn<void,address,address> relation;
    cfn<void,address> release_key;
};
extern "C" void normalize_borrow_contract(address owner,usize stride,usize condition,
    BorrowContractHost host,BorrowEdgeMerge merge) on cpu
    requires nonzero(stride)
    requires nonzero(host.sources) requires nonzero(host.project)
    requires nonzero(host.origin) requires nonzero(host.relation) requires nonzero(host.release_key)
    requires nonzero(merge.compare) requires nonzero(merge.key)
    requires nonzero(merge.clauses.either) requires nonzero(merge.clauses.canonical)
    requires nonzero(merge.clauses.normalized);

extern "C" void union_borrow_edges(BorrowEdgeGroup group,BorrowEdgeGroup source,address path,BorrowEdgeMerge host) on cpu
    requires nonzero(group.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized);

address borrow_edge_condition(BorrowEdgeGroup group,address edge) on cpu;
u32 write_borrow_edge(BorrowEdgeGroup group,OrderedPlace place,address key,address incoming,BorrowEdgeMode mode,
    BorrowEdgeMerge host) on cpu requires nonzero(group.stride) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized);
