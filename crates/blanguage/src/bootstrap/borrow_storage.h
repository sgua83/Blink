module bootstrap.borrow_storage;

struct BorrowEdgeGroup { address tree; usize stride; usize condition; };
extern "C" void clone_borrow_edge_tree(BorrowEdgeGroup source,address output,cfn<void,address,address> key) on cpu;
extern "C" void release_borrow_edge_payload(address edge,usize condition,cfn<void,address> key) on cpu;
extern "C" address take_borrow_edge(BorrowEdgeGroup group,address edge,cfn<void,address> key) on cpu
    requires nonzero(group.stride);
extern "C" void release_borrow_edge_tree(BorrowEdgeGroup group,cfn<void,address> key) on cpu;
extern "C" void release_borrow_edge_tail(BorrowEdgeGroup group,address cursor,cfn<void,address> key) on cpu;
