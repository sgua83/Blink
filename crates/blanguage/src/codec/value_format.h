module codec.value_format;
import codec.builtin_type;
import codec.value_wire;
import codec.type_layout;
import codec.asset_io;
// Borrowed typed projections and construction slots for the shared value format.
// Callers retain original inputs, containers and the sole Reader position.

struct LittleEndianWord { u8 b0; u8 b1; u8 b2; u8 b3; };

// BLDATA v1 is a fixed little-endian header at the start of the file.
struct BldataWire {
    LittleEndianWord magic_low; LittleEndianWord magic_high; LittleEndianWord version;
    LittleEndianWord count; LittleEndianWord stride; LittleEndianWord steps;
};
enum BldataStatus : u32 { Valid=0; Magic=1; Version=2; Binding=3; Stride=4; Short=5; Extra=6; Platform=7; };
struct BldataHeader { BldataStatus status; u32 count; u32 stride; };
extern "C" BldataHeader decode_bldata_header(read BldataWire bytes) on cpu;
extern "C" void encode_bldata_header(write BldataWire bytes, u32 count, u32 stride, u32 steps) on cpu;

struct BldataLayout { u32 valid; u32 stride; };

struct BldataInput {
    address context;
    cfn<u32,address,address,u64> read_exact;
    cfn<BldataLayout,address> layout;
    cfn<BldataLength,address> length;
    cfn<address,address,u32> allocate;
    cfn<FileTail,address> tail;
};
struct FileWriteHost {
    address context;
    cfn<u32,address,address,u64> write_all;
    cfn<u32,address> flush;
};

// The input lends its initialized word storage through the end of this call.
extern "C" BldataStatus read_bldata(BldataInput host, u32 little_endian) on cpu
    requires nonzero(host.read_exact) requires nonzero(host.layout) requires nonzero(host.length)
    requires nonzero(host.allocate) requires nonzero(host.tail);
extern "C" u32 write_bldata(FileWriteHost host, u32 count, u32 stride, u32 steps,
    address words, u32 little_endian) on cpu
    requires nonzero(host.write_all) requires nonzero(host.flush);

enum TextureMipStatus:u32 { Valid=0; EmptyExtent=1; Overflow=2; Extent=3; TooMany=4; };
struct TextureMipResult { u64 bytes; TextureMipStatus status; };
struct TextureMipLayout { u64 levels; MipExtent next; };

extern "C" TextureMipResult texture_mip_accept(inout TextureMipLayout layout, MipExtent extent, u64 stride) on cpu;

enum BltexStatus:u32 {
    Valid=0; Input=1; Magic=2; Version=3; Dimension=4; Empty=5;
    EmptyExtent=6; Overflow=7; Extent=8; TooMany=9; Short=10; Extra=11;
};
struct BltexInput {
    address context;
    cfn<u32,address,address,u64> read_exact;
    cfn<u64,address,u32> select_format;
    cfn<void,address> begin;
    cfn<address,address,u64> reserve;
    cfn<void,address,MipExtent> commit;
    cfn<FileTail,address> tail;
};
struct BltexMipInput { MipExtent extent; Bytes pixels; };
struct BltexSource {
    address context;
    cfn<BltexMipInput,address,u32> mip;
};

extern "C" BltexStatus read_bltex(u32 dimensions, u64 bytes, u32 disk, BltexInput input) on cpu
    requires nonzero(input.read_exact) requires nonzero(input.select_format) requires nonzero(input.begin)
    requires nonzero(input.reserve) requires nonzero(input.commit) requires nonzero(input.tail);
extern "C" u32 write_bltex(u32 dimensions, u32 format, u32 count, BltexSource source, FileWriteHost output) on cpu
    requires nonzero(source.mip) requires nonzero(output.write_all) requires nonzero(output.flush);


struct Span { address data; u64 count; u64 stride; };

struct Component { u32 scalar; u32 word; };

struct Field { Bytes name; u32 word; address ty; };

struct Variant { Bytes name; u32 discriminant; address ty; };

struct Parameter { u32 access; address ty; };

struct Function { address result; Span parameters; Span contracts; };

struct Type {
 Bytes name; Span arguments; Span values; u32 size; u32 alignment;
 Span components; Span fields; address view; address array;
 u32 enumeration; u32 result; Span variants; address dataset;
 Bytes cleanup; u32 cleanup_present; address function;
};

struct TypeName {
 Bytes name; u32 canonical; Span arguments; u32 dataset; u32 view; u32 tile;
 address count; Span contracts; u32 contracts_present;
};

struct Argument { u32 kind; address value; };

struct Shape { u32 kind; u32 literal; Bytes name; address expression; };

struct Expression {
 u32 kind; u32 literal; Bytes name; address a; address b; address c;
 Span arguments; Span types; u32 types_present; address ty; u32 target;
 u64 start; u64 end;
};

struct Predicate {
 u32 kind; Bytes first; Bytes second; Bytes third; address condition;
 Span intervals; u32 access; u32 access_present;
};

struct Interval { address lower; address upper; };

struct Condition { u32 kind; u32 literal; Bytes name; address a; address b; address constant; };

struct Constant { address ty; Span bits; };

struct Host {
 cfn<void,address,address,u64> append;
 cfn<Type,address> ensures memory(read) ty;
 cfn<Component,address> ensures memory(read) component;
 cfn<Field,address> ensures memory(read) field;
 cfn<Variant,address> ensures memory(read) variant;
 cfn<Function,address> ensures memory(read) function;
 cfn<Parameter,address> ensures memory(read) parameter;
 cfn<TypeName,address> ensures memory(read) type_name;
 cfn<Argument,address> ensures memory(read) argument;
 cfn<Shape,address> ensures memory(read) shape;
 cfn<Expression,address> ensures memory(read) expression;
 cfn<Predicate,address> ensures memory(read) predicate;
 cfn<Interval,address> ensures memory(read) interval;
 cfn<Condition,address> ensures memory(read) condition;
 cfn<Constant,address> ensures memory(read) constant;
};

// The same borrowed source fields also produce UTF-8 textual identities.
extern "C" void write_source_type_name(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.condition) requires nonzero(host.constant);
extern "C" void write_expression_name(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.condition) requires nonzero(host.constant);
extern "C" void write_contract_names(Span values,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.condition) requires nonzero(host.constant);

struct SourceMath { u32 present; u32 operation; u32 arity; u32 extremum; };
extern "C" SourceMath source_math(Bytes name) on cpu;

enum SourceBasicKind:u32 { Other=0; Never=1; Acceleration=2; };
enum SourceTextureKind:u32 { Missing=0; D2=2; D3=3; };
struct SourceFormat { u32 present; TexelFormat value; };
struct SourceTexture { SourceTextureKind kind; SourceFormat format; address length; };

extern "C" SourceBasicKind source_basic_kind(address source,Host host) on cpu requires nonzero(host.type_name);
extern "C" u32 source_mentions_owned(address source,Host host) on cpu requires nonzero(host.type_name) requires nonzero(host.argument);
extern "C" u32 source_mentions(address source,Bytes name,Host host) on cpu requires nonzero(host.type_name) requires nonzero(host.argument);
extern "C" SourceFormat source_format_name(Bytes name) on cpu;
extern "C" u32 source_argument_shape(address source,Host host) on cpu requires nonzero(host.type_name) requires nonzero(host.argument);
extern "C" SourceTexture source_texture(address source,u32 arrays,Host host) on cpu requires nonzero(host.type_name) requires nonzero(host.argument);
extern "C" SourceFormat source_texture_format(address source,Host host) on cpu requires nonzero(host.type_name) requires nonzero(host.argument);


struct SourceSyntaxHost {
    cfn<void,address,Bytes,u32,u64> name;
    cfn<void,Span,u64,address> type_argument;
    cfn<void,address,address,Bytes> name_argument;
    cfn<void,address,address> contracts;
    cfn<void,address,address,u32,u32> dataset;
    cfn<void,Span,u64,address> value_argument;
    cfn<void,address,Bytes> release_argument;
    cfn<void,address> view;
};
extern "C" void type_syntax(address source,address output,Host host,SourceSyntaxHost construct) on cpu requires nonzero(host.ty) requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(construct.name) requires nonzero(construct.type_argument) requires nonzero(construct.name_argument) requires nonzero(construct.contracts) requires nonzero(construct.dataset) requires nonzero(construct.view) requires nonzero(construct.value_argument) requires nonzero(construct.release_argument);
extern "C" void function_syntax(address source,address output,Host host,SourceSyntaxHost construct) on cpu requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(construct.name) requires nonzero(construct.name_argument) requires nonzero(construct.contracts);
extern "C" void write_function_name(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.condition) requires nonzero(host.constant);


struct ViewWalkFailure { address ty; u32 tag; };
struct ViewWalkHost {
    cfn<u32,address> ensures memory(read) contains;
    cfn<u32,address,address,u32> ensures memory(read) tag;
    cfn<void,address,u32,address> emit;
};
extern "C" void view_fields(address source,u32 base,Host host,address context,
    cfn<void,address,u32,address> emit) on cpu
    requires nonzero(host.ty) requires nonzero(host.variant) requires nonzero(host.field) requires nonzero(emit);
extern "C" ViewWalkFailure visit_view_fields(address source,u32 base,Host host,address context,ViewWalkHost visit) on cpu
    requires nonzero(host.ty) requires nonzero(host.variant) requires nonzero(host.field)
    requires nonzero(visit.contains) requires nonzero(visit.tag) requires nonzero(visit.emit);



enum AccessTag:u32 { Value=0; Read=1; Write=2; InOut=3; Atomic=4; };

enum TargetTag:u32 { Compute=0; Cpu=1; Gpu=2; };

enum ArgumentTag:u32 { Type=0; Value=1; };

enum ExpressionTag:u32 { Number=0; StaticU32=1; Bool=2; Name=3; Member=4; Index=5; Call=6; Invoke=7; Construct=8; Specialize=9; FunctionRef=10; Cooperate=11; Target=12; Unary=13; Binary=14; Select=15; };

enum ConditionTag:u32 { Name=0; Number=1; Bool=2; Member=3; Unary=4; Binary=5; StaticU32=6; Constant=7; };

enum PredicateTag:u32 { Prefix=0; Nonzero=1; Nonempty=2; Contiguous=3; Memory=4; Index=5; Range=6; SameLength=7; Initialized=8; Cleanup=9; };

struct TypeFields {
 address name;address arguments;address values;address size;address alignment;
 address components;address fields;address view;address array;
 address enumeration;address result;address variants;address dataset;address cleanup;address function;
};

struct NameFields { address name;address canonical;address arguments;address dataset;address view;address tile;address count;address contracts; };

struct FunctionFields { address result;address parameters;address contracts; };

struct ConstantFields { address ty;address bits; };

struct ExpressionFields { address text;address a;address b;address c;address arguments;address types;address ty;address target;address literal; };

struct ConditionFields { address text;address a;address b;address literal;address constant; };

struct PredicateFields { address first;address second;address third;address condition;address intervals;address access; };

enum RowKind:u32 { Type=0; Field=1; Variant=2; Parameter=3; Interval=4; Expression=5; Predicate=6; };
enum OptionalKind:u32 { Type=0; Name=1; Function=2; Shape=3; Predicates=4; Arguments=5; };
struct ReadRow { address first; address second; address third; };

struct ReadHost {
 address context;
 cfn<TypeFields,address> ensures memory(read) type_fields;
 cfn<NameFields,address> ensures memory(read) name_fields;
 cfn<FunctionFields,address> ensures memory(read) function_fields;
 cfn<ConstantFields,address> ensures memory(read) constant_fields;
 cfn<ReadStatus,address,address,Bytes> text;
 cfn<ReadStatus,address,address,Bytes> string_option;
 cfn<void,address,u32> push_u32;
 cfn<void,address,u64> push_u64;
 cfn<void,address,BuiltinScalar,u32> push_component;
 cfn<ReadRow,address,RowKind> row;
 cfn<address,address,ArgumentTag> argument;
 cfn<address,address,OptionalKind> optional_value;
 cfn<address,address> shape_expression;
 cfn<void,address,u32> shape_literal;
 cfn<ReadStatus,address,address,Bytes> shape_name;
 cfn<ExpressionFields,address,ExpressionTag> expression;
 cfn<ConditionFields,address,ConditionTag> condition;
 cfn<PredicateFields,address,PredicateTag> predicate;
 cfn<void,address,AccessTag> access;
 cfn<void,address,TargetTag> target;
 cfn<void,address,AccessTag> optional_access;
 cfn<void,address,u64,u64> expression_span;
};

struct ContractBufferFields {address name;address access;address ty;address stride;address count;};

struct ContractBufferWriter {cfn<void,address,address> name;cfn<void,address,address> access;cfn<void,address,address> ty;cfn<void,address,address> stride;cfn<void,address,address> count;};

struct ContractBufferReader {cfn<ReadStatus,address,address> name;cfn<ReadStatus,address,address> access;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> stride;cfn<ReadStatus,address,address> count;};

struct ContractUniformFields {address name;address ty;address offset;address ranges;};

struct ContractUniformWriter {cfn<void,address,address> name;cfn<void,address,address> ty;cfn<void,address,address> offset;cfn<void,address,address> ranges;};

struct ContractUniformReader {cfn<ReadStatus,address,address> name;cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> offset;cfn<ReadStatus,address,address> ranges;};

struct ContractTextureBindingFields {address name;address count;address dimension;address format;};

struct ContractTextureBindingWriter {cfn<void,address,address> name;cfn<void,address,address> count;cfn<void,address,address> dimension;cfn<void,address,address> format;};

struct ContractTextureBindingReader {cfn<ReadStatus,address,address> name;cfn<ReadStatus,address,address> count;cfn<ReadStatus,address,address> dimension;cfn<ReadStatus,address,address> format;};

struct ContractPrefixCountFields {address binding;address word;};

struct ContractPrefixCountWriter {cfn<void,address,address> binding;cfn<void,address,address> word;};

struct ContractPrefixCountReader {cfn<ReadStatus,address,address> binding;cfn<ReadStatus,address,address> word;};

struct ContractPrefixRelationFields {address domain;address domain_region;address count;};

struct ContractPrefixRelationWriter {cfn<void,address,address> domain;cfn<void,address,address> domain_region;cfn<void,address,address> count;};

struct ContractPrefixRelationReader {cfn<ReadStatus,address,address> domain;cfn<ReadStatus,address,address> domain_region;cfn<ReadStatus,address,address> count;};

struct ContractElementRangeFields {address binding;address offset;address scalar;address intervals;address known_bits;};

struct ContractElementRangeWriter {cfn<void,address,address> binding;cfn<void,address,address> offset;cfn<void,address,address> scalar;cfn<void,address,address> intervals;cfn<void,address,address> known_bits;};

struct ContractElementRangeReader {cfn<ReadStatus,address,address> binding;cfn<ReadStatus,address,address> offset;cfn<ReadStatus,address,address> scalar;cfn<ReadStatus,address,address> intervals;cfn<ReadStatus,address,address> known_bits;};

struct ContractElementFactRangeFields {address range;};

struct ContractElementFactRangeWriter {cfn<void,address,address> range;};

struct ContractElementFactRangeReader {cfn<ReadStatus,address,address> range;};

struct ContractElementFactIndexFields {address binding;address offset;address target;};

struct ContractElementFactIndexWriter {cfn<void,address,address> binding;cfn<void,address,address> offset;cfn<void,address,address> target;};

struct ContractElementFactIndexReader {cfn<ReadStatus,address,address> binding;cfn<ReadStatus,address,address> offset;cfn<ReadStatus,address,address> target;};

struct ContractCallParameterKindValueFields {address ty;};

struct ContractCallParameterKindValueWriter {cfn<void,address,address> ty;};

struct ContractCallParameterKindValueReader {cfn<ReadStatus,address,address> ty;};

struct ContractCallParameterKindReferenceFields {address ty;address access;};

struct ContractCallParameterKindReferenceWriter {cfn<void,address,address> ty;cfn<void,address,address> access;};

struct ContractCallParameterKindReferenceReader {cfn<ReadStatus,address,address> ty;cfn<ReadStatus,address,address> access;};

struct ContractPairFields {address first;address second;};

struct ContractPairWriter {cfn<void,address,address> first;cfn<void,address,address> second;};

struct ContractPairReader {cfn<ReadStatus,address,address> first;cfn<ReadStatus,address,address> second;};

struct ContractTextureDimensionVariants{cfn<ReadStatus,address,address> d2;cfn<ReadStatus,address,address> d3;};

struct ContractTextureFormatVariants{cfn<ReadStatus,address,address> rgba32float;cfn<ReadStatus,address,address> rgba8unorm;cfn<ReadStatus,address,address> rgba8srgb;cfn<ReadStatus,address,address> r8unorm;cfn<ReadStatus,address,address> rg16unorm;cfn<ReadStatus,address,address> rgb10a2unorm;cfn<ReadStatus,address,address> r11g11b10float;cfn<ReadStatus,address,address> r16float;};

struct ContractElementFactVariants{cfn<ReadStatus,address,address> range;cfn<ReadStatus,address,address> index;};

struct ContractAccessVariants{cfn<ReadStatus,address,address> value;cfn<ReadStatus,address,address> read;cfn<ReadStatus,address,address> write;cfn<ReadStatus,address,address> inout;cfn<ReadStatus,address,address> atomic;};

struct ContractTargetVariants{cfn<ReadStatus,address,address> compute;cfn<ReadStatus,address,address> cpu;cfn<ReadStatus,address,address> gpu;};

struct ContractCallParameterKindVariants{cfn<ReadStatus,address,address> value;cfn<ReadStatus,address,address> reference;};

struct ContractContractKindVariants{cfn<ReadStatus,address,address> requires;cfn<ReadStatus,address,address> ensures;};

struct ContractScalarVariants{cfn<ReadStatus,address,address> f32;cfn<ReadStatus,address,address> u32;cfn<ReadStatus,address,address> i32;cfn<ReadStatus,address,address> bool;cfn<ReadStatus,address,address> u64;cfn<ReadStatus,address,address> i64;cfn<ReadStatus,address,address> f64;cfn<ReadStatus,address,address> u8;cfn<ReadStatus,address,address> i8;cfn<ReadStatus,address,address> u16;cfn<ReadStatus,address,address> i16;};

struct SubgroupFields { u32 basic; u32 vote; u32 arithmetic; u32 ballot; u32 shuffle; u32 shuffle_relative; u32 extended_types; };

struct DeviceFields { u32 ray_query; u32 float64; u32 integer8; u32 integer16; u32 atomic64; u32 shared_atomic64; u32 float32_preserve; u32 float64_preserve; u32 sorting; u32 maximal_reconvergence; u32 texture_indexing; u32 position_fetch; SubgroupFields subgroup; };

struct ContractTripleFields {address first;address second;address third;};

struct ContractTripleWriter {cfn<void,address,address> first;cfn<void,address,address> second;cfn<void,address,address> third;};

struct ContractTripleReader {cfn<ReadStatus,address,address> first;cfn<ReadStatus,address,address> second;cfn<ReadStatus,address,address> third;};

extern "C" void write_type(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.component) requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.interval) requires nonzero(host.condition) requires nonzero(host.constant);

extern "C" ReadStatus read_type(Bytes input,inout u64 position,address output,ReadHost host) on cpu requires nonzero(host.type_fields) requires nonzero(host.name_fields) requires nonzero(host.function_fields) requires nonzero(host.constant_fields) requires nonzero(host.text) requires nonzero(host.string_option) requires nonzero(host.push_u32) requires nonzero(host.push_u64) requires nonzero(host.push_component) requires nonzero(host.row) requires nonzero(host.argument) requires nonzero(host.optional_value) requires nonzero(host.shape_expression) requires nonzero(host.shape_literal) requires nonzero(host.shape_name) requires nonzero(host.expression) requires nonzero(host.condition) requires nonzero(host.predicate) requires nonzero(host.access) requires nonzero(host.target) requires nonzero(host.optional_access) requires nonzero(host.expression_span);





extern "C" ReadStatus read_predicate(Bytes input,inout u64 position,address output,ReadHost host) on cpu requires nonzero(host.type_fields) requires nonzero(host.name_fields) requires nonzero(host.function_fields) requires nonzero(host.constant_fields) requires nonzero(host.text) requires nonzero(host.string_option) requires nonzero(host.push_u32) requires nonzero(host.push_u64) requires nonzero(host.push_component) requires nonzero(host.row) requires nonzero(host.argument) requires nonzero(host.optional_value) requires nonzero(host.shape_expression) requires nonzero(host.shape_literal) requires nonzero(host.shape_name) requires nonzero(host.expression) requires nonzero(host.condition) requires nonzero(host.predicate) requires nonzero(host.access) requires nonzero(host.target) requires nonzero(host.optional_access) requires nonzero(host.expression_span);









extern "C" void contract_write_sequence(u64 count,address iterator,address output,cfn<address,address> next,cfn<void,address,address> element,cfn<void,address,address,u64> append) on cpu requires nonzero(next) requires nonzero(element) requires nonzero(append);

extern "C" ReadStatus contract_read_sequence(Bytes input,inout u64 position,address context,address output,cfn<ReadStatus,address,address> push) on cpu requires nonzero(push);

extern "C" void contract_write_option(address value,address output,cfn<void,address,address> element,cfn<void,address,address,u64> append) on cpu requires nonzero(element) requires nonzero(append);

extern "C" ReadStatus contract_read_option(Bytes input,inout u64 position,address context,address output,cfn<ReadStatus,address,address> some,cfn<void,address> none) on cpu requires nonzero(some) requires nonzero(none);

extern "C" void contract_write_trimmed(Span values,address output,cfn<u32,address> is_empty,cfn<void,address,address> element,cfn<void,address,address,u64> append) on cpu requires nonzero(is_empty) requires nonzero(element) requires nonzero(append);

extern "C" void contract_write_text(Bytes value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_text(Bytes input,inout u64 position,address context,address output,cfn<ReadStatus,address,address,Bytes> text) on cpu requires nonzero(text);

extern "C" void contract_write_u8(u8 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_u8(Bytes input,inout u64 position,inout u8 output) on cpu;

extern "C" void contract_write_u16(u16 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_u16(Bytes input,inout u64 position,inout u16 output) on cpu;

extern "C" void contract_write_u32(u32 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_u32(Bytes input,inout u64 position,inout u32 output) on cpu;

extern "C" void contract_write_u64(u64 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_u64(Bytes input,inout u64 position,inout u64 output) on cpu;

extern "C" void contract_write_usize(u64 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_usize(Bytes input,inout u64 position,inout u64 output) on cpu;

extern "C" void contract_write_bool(u32 value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_bool(Bytes input,inout u64 position,inout u32 output) on cpu;

extern "C" void contract_write_buffer(address output,ContractBufferFields fields,ContractBufferWriter host) on cpu requires nonzero(host.name) requires nonzero(host.access) requires nonzero(host.ty) requires nonzero(host.stride) requires nonzero(host.count);

extern "C" ReadStatus contract_read_buffer(address context,ContractBufferFields fields,ContractBufferReader host) on cpu requires nonzero(host.name) requires nonzero(host.access) requires nonzero(host.ty) requires nonzero(host.stride) requires nonzero(host.count);

extern "C" void contract_write_uniform(address output, ContractUniformFields fields, ContractUniformWriter host,
    u32 constrained, cfn<void,address,address,u64> append) on cpu
    requires nonzero(host.name) requires nonzero(host.ty) requires nonzero(host.offset)
    requires nonzero(host.ranges) requires nonzero(append);

extern "C" ReadStatus contract_read_uniform(Bytes input, inout u64 position, address context,
    ContractUniformFields fields, ContractUniformReader host) on cpu
    requires nonzero(host.name) requires nonzero(host.ty) requires nonzero(host.offset) requires nonzero(host.ranges);

extern "C" void contract_write_texture_dimension_d2(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_dimension_d3(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_rgba32float(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_rgba8unorm(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_rgba8srgb(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_r8unorm(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_rg16unorm(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_rgb10a2unorm(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_r11g11b10float(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_format_r16float(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_texture_binding(address output,ContractTextureBindingFields fields,ContractTextureBindingWriter host) on cpu requires nonzero(host.name) requires nonzero(host.count) requires nonzero(host.dimension) requires nonzero(host.format);

extern "C" ReadStatus contract_read_texture_binding(address context,ContractTextureBindingFields fields,ContractTextureBindingReader host) on cpu requires nonzero(host.name) requires nonzero(host.count) requires nonzero(host.dimension) requires nonzero(host.format);

extern "C" void contract_write_prefix_count(address output,ContractPrefixCountFields fields,ContractPrefixCountWriter host) on cpu requires nonzero(host.binding) requires nonzero(host.word);

extern "C" ReadStatus contract_read_prefix_count(address context,ContractPrefixCountFields fields,ContractPrefixCountReader host) on cpu requires nonzero(host.binding) requires nonzero(host.word);

extern "C" void contract_write_prefix_relation(address output,ContractPrefixRelationFields fields,ContractPrefixRelationWriter host) on cpu requires nonzero(host.domain) requires nonzero(host.domain_region) requires nonzero(host.count);

extern "C" ReadStatus contract_read_prefix_relation(address context,ContractPrefixRelationFields fields,ContractPrefixRelationReader host) on cpu requires nonzero(host.domain) requires nonzero(host.domain_region) requires nonzero(host.count);

extern "C" void contract_write_element_range(address output,ContractElementRangeFields fields,ContractElementRangeWriter host) on cpu requires nonzero(host.binding) requires nonzero(host.offset) requires nonzero(host.scalar) requires nonzero(host.intervals) requires nonzero(host.known_bits);

extern "C" ReadStatus contract_read_element_range(address context,ContractElementRangeFields fields,ContractElementRangeReader host) on cpu requires nonzero(host.binding) requires nonzero(host.offset) requires nonzero(host.scalar) requires nonzero(host.intervals) requires nonzero(host.known_bits);

extern "C" void contract_write_element_fact_range(address output,ContractElementFactRangeFields fields,ContractElementFactRangeWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.range) requires nonzero(append);

extern "C" ReadStatus contract_read_element_fact_range(address context,ContractElementFactRangeFields fields,ContractElementFactRangeReader host) on cpu requires nonzero(host.range);

extern "C" void contract_write_element_fact_index(address output,ContractElementFactIndexFields fields,ContractElementFactIndexWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.binding) requires nonzero(host.offset) requires nonzero(host.target) requires nonzero(append);

extern "C" ReadStatus contract_read_element_fact_index(address context,ContractElementFactIndexFields fields,ContractElementFactIndexReader host) on cpu requires nonzero(host.binding) requires nonzero(host.offset) requires nonzero(host.target);

extern "C" void contract_write_access_value(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_access_read(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_access_write(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_access_inout(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_access_atomic(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_target_compute(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_target_cpu(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_target_gpu(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_call_parameter_kind_value(address output,ContractCallParameterKindValueFields fields,ContractCallParameterKindValueWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.ty) requires nonzero(append);

extern "C" ReadStatus contract_read_call_parameter_kind_value(address context,ContractCallParameterKindValueFields fields,ContractCallParameterKindValueReader host) on cpu requires nonzero(host.ty);

extern "C" void contract_write_call_parameter_kind_reference(address output,ContractCallParameterKindReferenceFields fields,ContractCallParameterKindReferenceWriter host,cfn<void,address,address,u64> append) on cpu requires nonzero(host.ty) requires nonzero(host.access) requires nonzero(append);

extern "C" ReadStatus contract_read_call_parameter_kind_reference(address context,ContractCallParameterKindReferenceFields fields,ContractCallParameterKindReferenceReader host) on cpu requires nonzero(host.ty) requires nonzero(host.access);

extern "C" void contract_write_contract_kind_requires(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_contract_kind_ensures(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_f32(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_u32(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_i32(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_bool(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_u64(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_i64(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_f64(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_u8(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_i8(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_u16(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_scalar_i16(address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" void contract_write_pair(address output,ContractPairFields fields,ContractPairWriter host) on cpu requires nonzero(host.first) requires nonzero(host.second);

extern "C" ReadStatus contract_read_pair(address context,ContractPairFields fields,ContractPairReader host) on cpu requires nonzero(host.first) requires nonzero(host.second);

extern "C" ReadStatus contract_read_texture_dimension(Bytes input,inout u64 position,address context,address output,ContractTextureDimensionVariants host) on cpu requires nonzero(host.d2) requires nonzero(host.d3);

extern "C" ReadStatus contract_read_texture_format(Bytes input,inout u64 position,address context,address output,ContractTextureFormatVariants host) on cpu requires nonzero(host.rgba32float) requires nonzero(host.rgba8unorm) requires nonzero(host.rgba8srgb) requires nonzero(host.r8unorm) requires nonzero(host.rg16unorm) requires nonzero(host.rgb10a2unorm) requires nonzero(host.r11g11b10float) requires nonzero(host.r16float);

extern "C" ReadStatus contract_read_element_fact(Bytes input,inout u64 position,address context,address output,ContractElementFactVariants host) on cpu requires nonzero(host.range) requires nonzero(host.index);

extern "C" ReadStatus contract_read_access(Bytes input,inout u64 position,address context,address output,ContractAccessVariants host) on cpu requires nonzero(host.value) requires nonzero(host.read) requires nonzero(host.write) requires nonzero(host.inout) requires nonzero(host.atomic);

extern "C" ReadStatus contract_read_target(Bytes input,inout u64 position,address context,address output,ContractTargetVariants host) on cpu requires nonzero(host.compute) requires nonzero(host.cpu) requires nonzero(host.gpu);

extern "C" ReadStatus contract_read_call_parameter_kind(Bytes input,inout u64 position,address context,address output,ContractCallParameterKindVariants host) on cpu requires nonzero(host.value) requires nonzero(host.reference);

extern "C" ReadStatus contract_read_contract_kind(Bytes input,inout u64 position,address context,address output,ContractContractKindVariants host) on cpu requires nonzero(host.requires) requires nonzero(host.ensures);

extern "C" ReadStatus contract_read_scalar(Bytes input,inout u64 position,address context,address output,ContractScalarVariants host) on cpu requires nonzero(host.f32) requires nonzero(host.u32) requires nonzero(host.i32) requires nonzero(host.bool) requires nonzero(host.u64) requires nonzero(host.i64) requires nonzero(host.f64) requires nonzero(host.u8) requires nonzero(host.i8) requires nonzero(host.u16) requires nonzero(host.i16);

extern "C" void contract_write_ast_type(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.component) requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.interval) requires nonzero(host.condition) requires nonzero(host.constant);

extern "C" void contract_write_ast_predicate(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.component) requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.interval) requires nonzero(host.condition) requires nonzero(host.constant);

extern "C" void contract_write_ast_condition(address source,address output,Host host) on cpu requires nonzero(host.append) requires nonzero(host.ty) requires nonzero(host.component) requires nonzero(host.field) requires nonzero(host.variant) requires nonzero(host.function) requires nonzero(host.parameter) requires nonzero(host.type_name) requires nonzero(host.argument) requires nonzero(host.shape) requires nonzero(host.expression) requires nonzero(host.predicate) requires nonzero(host.interval) requires nonzero(host.condition) requires nonzero(host.constant);

extern "C" ReadStatus contract_read_ast_condition(Bytes input,inout u64 position,address output,ReadHost host) on cpu requires nonzero(host.type_fields) requires nonzero(host.name_fields) requires nonzero(host.function_fields) requires nonzero(host.constant_fields) requires nonzero(host.text) requires nonzero(host.string_option) requires nonzero(host.push_u32) requires nonzero(host.push_u64) requires nonzero(host.push_component) requires nonzero(host.row) requires nonzero(host.argument) requires nonzero(host.optional_value) requires nonzero(host.shape_expression) requires nonzero(host.shape_literal) requires nonzero(host.shape_name) requires nonzero(host.expression) requires nonzero(host.condition) requires nonzero(host.predicate) requires nonzero(host.access) requires nonzero(host.target) requires nonzero(host.optional_access) requires nonzero(host.expression_span);

extern "C" void contract_write_subgroup_capabilities(SubgroupFields value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_subgroup_capabilities(Bytes input,inout u64 position,inout SubgroupFields output) on cpu;

extern "C" DeviceFields union_device_requirements(DeviceFields existing, DeviceFields required) on cpu;
extern "C" void contract_write_device_requirements(DeviceFields value,address output,cfn<void,address,address,u64> append) on cpu requires nonzero(append);

extern "C" ReadStatus contract_read_device_requirements(Bytes input,inout u64 position,inout DeviceFields output) on cpu;

extern "C" void contract_write_triple(address output,ContractTripleFields fields,ContractTripleWriter host) on cpu requires nonzero(host.first) requires nonzero(host.second) requires nonzero(host.third);

extern "C" ReadStatus contract_read_triple(address context,ContractTripleFields fields,ContractTripleReader host) on cpu requires nonzero(host.first) requires nonzero(host.second) requires nonzero(host.third);

address item(Span values,u64 index) on cpu;
