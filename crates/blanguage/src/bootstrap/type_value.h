module bootstrap.type_value;
import codec.builtin_type;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.signatures;
import bootstrap.clause_storage;

// Descriptors borrow the actual semantic input. Host owns bound temporaries
// and the final Ty containers.
struct Type { address value; NameBytes name; u64 arguments; u32 flags; u32 canonical; };
struct Facts { u32 numeric; u32 integer; u64 components; NameBytes name; };
struct Count { u32 present; u32 value; };
struct Extent { u32 size; u32 alignment; };
struct PhysicalShape { u32 size; u32 alignment_order; };
struct TypeSource { TypeRef node; Span span; };
enum Site:u32 { Root=0; Record=1; Field=2; Variant=3; CleanupParameter=4; };
enum Binding:u32 { Record=0; Cleanup=1; };

enum Query:u32 {
    Complete=0; Function=1; Child=2; Dataset=3; SpecializeCleanup=4; Bind=5;
    ShapeArgument=6; Family=7; VariantTag=8; Reference=9; FieldCount=10; RecordStride=11;
};
enum Stage:u32 {
    Start=0; FunctionDone=1; TaskAfterChild=2; TaskBuild=3;
    OwnedAfterChild=4; OwnedSave=5; OwnedBindResult=6; OwnedCheckResult=7;
    OwnedParameter=8; OwnedAfterParameter=9; OwnedFinish=10;
    ResultItem=11; ResultAfterChild=12; ResultSave=13;
    ArrayAfterChild=14; ArrayCount=15; ArrayBuild=16;
    RecordTypeItem=17; RecordTypeAfterChild=18; RecordTypeFamily=19; RecordTypeAccepted=20;
    RecordConstItem=21; RecordConstStore=22; RecordRepresentation=23; RecordRepresentationReady=24;
    VariantItem=25; VariantTagged=26; VariantPayload=27; VariantAfterChild=28; VariantStore=29;
    FieldItem=30; FieldBound=31; FieldCount=32; FieldReference=33; FieldStore=34; RecordStride=35;
};
// This is the existing B type query's continuation. Ty and all partially built
// native containers remain in its original Frame; descriptors only borrow them.
struct Cursor {
    Type value; BuiltinKind kind; Stage stage; u32 wrap; u64 index;
    Type temporary; SignatureNode declaration; u32 scalar; Count count; Extent payload;
    NameBytes release_name; NameBytes payload_name;
};
struct TypeState { Cursor cursor; OrderedTree members; };
struct FrameShape { u32 bytes; u32 alignment; };
struct FrameLayout { u64 stride; u64 data; };
struct RootFrame { address context; FrameLayout layout; };
struct FrameInput { Type value; BuiltinKind kind; };
struct FrameHost {
    FrameLayout layout;
    address active;
    address result;
    cfn<FrameInput,address,address,Type,Site,u64> child;
    cfn<u32,address,address,address> finish;
};
struct Request {
    Query kind; Site site; Binding binding; u64 index; Type temporary; TypeSource source;
    address context;
};
enum TypeReply:u32 { Unit()=0; Bound(Type)=1; Scalar(u32)=2; Extent(Count)=3; };

struct CleanupArgs { Type release; address declaration; };
struct ArrayArgs { u32 count; Extent extent; };
struct NamedU32 { NameBytes name; u32 value; };
enum TypeOp:u32 {
    Builtin()=0; Unit()=1; View()=2; Argument(u64)=3; Cleanup(CleanupArgs)=4;
    Owner()=5; CleanupIdentity()=6; OwnerMatches()=7; UseOwner()=8; SavePayload()=9;
    Result(Extent)=10; CurrentShape()=11; Array(ArrayArgs)=12; Record(address)=13;
    TypeArgument(NameBytes)=14; ConstArgument(NamedU32)=15; ArgumentsDone()=16;
    RecordIdentity()=17; SimpleEnum()=18; BeginVariants()=19; Variant(NamedU32)=20;
    VariantsDone(Extent)=21; BeginRecord()=22; DatasetField()=23; ReferenceDataset(Count)=24;
    Field(NamedU32)=25; UseRecord(Extent)=26; Facts()=27; Views()=28; Task(u32)=29;
};
enum TypeOpResult:u32 {
    Unit()=0; Flag(u32)=1; Bytes(NameBytes)=2; Type(Type)=3;
    Extent(Extent)=4; Shape(PhysicalShape)=5; Facts(Facts)=6;
};

struct Host {
    cfn<void,address,Site,u64,u32,NameBytes> failure;
    cfn<TypeOpResult,address,TypeOp> op;
};


extern "C" RootFrame type_frame_root(inout TraversalStack frames,FrameShape shape,FrameInput input) on cpu
    requires nonzero(shape.alignment);
extern "C" void type_frames_drop(inout TraversalStack frames,FrameLayout layout,cfn<void,address> release) on cpu
    requires nonzero(release);
extern "C" bool type_advance(inout TraversalStack frames,FrameHost frame_host,Host host,TypeReply reply,address pending) on cpu
    requires nonzero(frame_host.layout.stride) requires nonzero(frame_host.child) requires nonzero(frame_host.finish)
    requires nonzero(host.failure) requires nonzero(host.op);
