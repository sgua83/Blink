module bootstrap.type_layout;
import codec.type_layout;
import codec.layout;
import codec.builtin_type;
import bootstrap.names;

enum StorageMode:u32 { Borrow=0; CleanupBorrow=1; CleanupRequirement=2; };
enum StorageNeed:u32 {
    Absent=0; Present=1; Contract=2; Field=3; Variant=4; Array=5; Dataset=6;
};
struct StorageCursor { usize next; StorageMode mode; };
struct StorageStep { usize index; StorageNeed need; };
extern "C" StorageStep storage_step(inout StorageCursor cursor, read TypeNode node,
    u32 empty_dataset, u32 found, address visited, NameBytes name) on cpu;

enum ReferenceNeed:u32 {
    Done=0; Signature=1; Parameter=2; Result=3;
    Argument=4; Field=5; Variant=6; Array=7; View=8; Dataset=9;
};
struct ReferenceCursor { usize next; u32 phase; };
struct ReferenceShape {
    usize arguments; usize fields; usize variants; usize parameters;
    u32 signature; u32 result; u32 array; u32 view; u32 dataset;
};
struct ReferenceStep { usize index; ReferenceNeed need; };
extern "C" ReferenceStep reference_step(inout ReferenceCursor cursor, read ReferenceShape shape,
    address visited, NameBytes name) on cpu;

extern "C" usize dataset_count(address value, TypeHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child);
// Each path is borrowed for the duration of emit. A dataset root emits zero indices.
extern "C" void dataset_path(address value, usize ordinal, TypeHost host, address context,
    cfn<void,address,address,usize> emit) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(emit);
extern "C" void dataset_paths(address value, TypeHost host, address context,
    cfn<void,address,address,usize> emit) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(emit);

enum FieldSelection:u32 { Borrow=0; Address=1; Task=2; };
enum FieldBranch:u32 { Empty=0; Leaf=1; Variant=2; Aggregate=3; };
struct FieldShape { FieldBranch branch; usize count; u32 alignment; };

FieldShape field_shape(address value, FieldHost host, FieldSelection selection) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child);
TypePart field_part(address value, FieldShape shape, usize index, FieldHost host) on cpu
    requires nonzero(host.types.child) requires nonzero(host.part);

extern "C" void visit_fields(address value, FieldHost host, FieldSelection selection, address context,
    cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.types.inspect) requires nonzero(host.types.child)
    requires nonzero(host.part) requires nonzero(emit);

struct MetadataRange { u32 start; u32 end; };
struct SnapshotColumnHost {
    cfn<u32,address,usize> ensures memory(read) word;
    cfn<MetadataRange,address,usize> ensures memory(read) metadata;
};
extern "C" void select_snapshot_columns(address columns, usize count, usize ranges, u32 write,
    address context, SnapshotColumnHost host) on cpu
    requires nonzero(host.word) requires nonzero(host.metadata);

extern "C" u32 zero_valid(address value, TypeHost host,
    cfn<u32,address,usize> ensures memory(read) discriminant) on cpu
    requires nonzero(host.inspect) requires nonzero(host.child) requires nonzero(discriminant);

enum MemberKind:u32 {
    Missing=0;
    Variant=1;
    HiddenView=2;
    Length=3;
    Declared=4;
    Swizzle=5;
    UnknownComponent=6;
    ComponentBounds=7;
};
struct MemberSelection { MemberKind kind; u32 count; TypePart part; array<u32,4> lanes; };
struct MemberHost {
    cfn<TypeNode,address> ensures memory(read) inspect;
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry;
    cfn<usize,address> ensures memory(read) swizzle_width;
};
extern "C" MemberSelection source_member(address value, Text name, MemberHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.entry) requires nonzero(host.swizzle_width);

struct VariantMember { u32 present; u32 discriminant; };
extern "C" VariantMember declared_variant(address value, Text name, usize count,
    cfn<PathEntry,address,Child,usize> ensures memory(read) entry) on cpu requires nonzero(entry);

struct DllComponent { BuiltinScalar scalar; u32 offset; u32 size; };
struct DllText {
    address output;
    cfn<void,address,LayoutText> append;
};
struct DllLayoutHost {
    DllText c;
    DllText rust;
    cfn<LayoutMatchNode,address> shape;
    cfn<LayoutField,address,u64> field;
    cfn<address,address> array_element;
    cfn<u32,address,u64> value;
    cfn<DllComponent,address,u64> component;
};
extern "C" bool dll_identifier(LayoutText name) on cpu;
extern "C" LayoutText dll_write_layout(address ty, LayoutText name, DllLayoutHost host) on cpu
    requires nonzero(host.c.append) requires nonzero(host.rust.append)
    requires nonzero(host.shape) requires nonzero(host.field) requires nonzero(host.array_element)
    requires nonzero(host.value) requires nonzero(host.component);
