module bootstrap.type_value;
import codec.builtin_type;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.signatures;
import bootstrap.clause_storage;

// Descriptors borrow the actual semantic input. Host owns bound temporaries
// and the final Ty containers.
struct Text { address bytes; u64 length; };
struct Type { address value; Text name; u64 arguments; u32 flags; u32 canonical; };
struct Facts { u32 numeric; u32 integer; u64 components; Text name; };
struct Count { u32 present; u32 value; };
struct Extent { u32 size; u32 alignment; };
struct PhysicalShape { u32 size; u32 alignment_order; };
struct TypeSource { TypeRef node; Span span; };
enum Site:u32 { Root=0; Record=1; Field=2; Variant=3; CleanupParameter=4; };
enum Binding:u32 { Record=0; Cleanup=1; };
enum Problem:u32 {
    Contracts=0; Texture=1; Void=2; Never=3; Tile=4; TaskArguments=5; TaskOverflow=6;
    OwnedArguments=7; ReleaseForm=8; ReleaseShape=9; DatasetView=10; OwnedCycle=11;
    ReleaseResult=12; ReleasePayload=13; ResultArguments=14; ResultType=15; ResultTile=16;
    ResultOverflow=17; ArrayArguments=18; ArrayType=19; ArrayTile=20; ArrayLength=21;
    ArrayOverflow=22; BuiltinArguments=23; RecordArguments=24; RecordType=25; RecordTile=26;
    Family=27; RecordValue=28; RecordDomain=29; RecordCycle=30; EnumScalar=31;
    VariantScalar=32; DuplicateVariantName=33; DuplicateTag=34; VariantTile=35;
    VariantOverflow=36; DuplicateField=37; FieldOverflow=38; AlignedOverflow=39;
    Stride=40; DatasetViewSpaced=41;
};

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

struct Host {
    cfn<void,address,Site,u64,Problem,u64> failure;
    cfn<void,address> builtin;
    cfn<void,address> unit;
    cfn<void,address> view;
    cfn<Type,address,u64> argument;
    cfn<u32,address,Type,address> cleanup;
    cfn<void,address> owner;
    cfn<NameBytes,address> cleanup_identity;
    cfn<bool,address> owner_matches;
    cfn<void,address> use_owner;
    cfn<Extent,address> save_payload;
    cfn<void,address,Extent> result;
    cfn<PhysicalShape,address> current_shape;
    cfn<void,address,u32,Extent> array;
    cfn<u32,address,address> record;
    cfn<void,address,NameBytes> type_argument;
    cfn<void,address,NameBytes,u32> const_argument;
    cfn<void,address> arguments_done;
    cfn<NameBytes,address> record_identity;
    cfn<void,address> simple_enum;
    cfn<void,address> begin_variants;
    cfn<Extent,address,NameBytes,u32> variant;
    cfn<void,address,Extent> variants_done;
    cfn<void,address> begin_record;
    cfn<Type,address> dataset_field;
    cfn<void,address,Count> reference_dataset;
    cfn<void,address,NameBytes,u32,Extent> field;
    cfn<PhysicalShape,address> record_shape;
    cfn<void,address,Extent> record_extent;
    cfn<void,address> use_record;
    cfn<Facts,address> facts;
    cfn<bool,address> views;
    cfn<bool,address,u32> task;
};


extern "C" RootFrame type_frame_root(inout TraversalStack frames,FrameShape shape,FrameInput input) on cpu
    requires nonzero(shape.alignment);
extern "C" void type_frames_drop(inout TraversalStack frames,FrameLayout layout,cfn<void,address> release) on cpu
    requires nonzero(release);
extern "C" bool type_advance(inout TraversalStack frames,FrameHost frame_host,Host host,TypeReply reply,address pending) on cpu
    requires nonzero(frame_host.layout.stride) requires nonzero(frame_host.child) requires nonzero(frame_host.finish)
    requires nonzero(host.failure) requires nonzero(host.builtin)
    requires nonzero(host.unit) requires nonzero(host.view) requires nonzero(host.argument) requires nonzero(host.cleanup)
    requires nonzero(host.owner) requires nonzero(host.cleanup_identity) requires nonzero(host.owner_matches)
    requires nonzero(host.use_owner) requires nonzero(host.save_payload) requires nonzero(host.result) requires nonzero(host.current_shape) requires nonzero(host.array)
    requires nonzero(host.record) requires nonzero(host.type_argument)
    requires nonzero(host.const_argument) requires nonzero(host.arguments_done) requires nonzero(host.record_identity)
    requires nonzero(host.simple_enum) requires nonzero(host.begin_variants)
    requires nonzero(host.variant) requires nonzero(host.variants_done) requires nonzero(host.begin_record)
    requires nonzero(host.dataset_field) requires nonzero(host.reference_dataset) requires nonzero(host.field)
    requires nonzero(host.record_shape) requires nonzero(host.record_extent)
    requires nonzero(host.use_record) requires nonzero(host.facts)
    requires nonzero(host.task) requires nonzero(host.views);
