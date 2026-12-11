module bootstrap.call_arguments_reach;
import bootstrap.borrow_storage;
import bootstrap.call_arguments_types;

enum BorrowInquiry:u32 { Active=0; Pending=1; PendingInPath=2; Content=3; Unresolved=4; Local=5; RelationReference=6; };
enum BorrowReachSourceKind:u32 { Other=0; Unresolved=1; Position=2; Contents=3; Relation=4; Child=5; Task=6; TaskOutput=7; };
enum BorrowReachRoot:u32 { Other=0; Resource=1; Dataset=2; Derived=3; Storage=4; };
enum BorrowReachLeaf:u32 {
    OriginPending=0; OriginLocal=1; OriginContent=2; OriginUnresolved=3;
    RelationPending=4; RelationContent=5; RelationUnresolved=6; RelationLocal=7; RelationReference=8;
};
struct BorrowReachSource {
    BorrowReachSourceKind kind;
    BorrowReachRoot root;
    u32 returned;
    usize outputs;
    address child;
    address initialized;
    address output_items;
};
enum BorrowVisibility:u32 { Carried=0; Public=1; Local=2; };
u32 impl_query_borrow_reach(
    BorrowOutputShape shape, address source, BorrowInquiry inquiry,
    address initial, u32 default_root, address context,
    cfn<u32,address> query,
    cfn<BorrowReachSource,address> describe,
    cfn<u32,address,address,BorrowReachLeaf> leaf) on cpu
    requires nonzero(query) requires nonzero(describe) requires nonzero(leaf);
