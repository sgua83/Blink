module bootstrap.signatures;
import bootstrap.ast_storage;

struct SignatureNode {
    StorageView storage;
    u64 offset;
};

extern "C" i32 compare_condition(SignatureNode left, SignatureNode right) on cpu;
extern "C" i32 compare_predicate(SignatureNode left, SignatureNode right) on cpu;
extern "C" bool same_signature(SignatureNode left, SignatureNode right) on cpu;
extern "C" u32 function_has_requires(SignatureNode declaration) on cpu;
extern "C" u32 function_writes_memory(SignatureNode declaration) on cpu;
struct MemoryPermission { u32 present; u32 access; };
extern "C" u32 contract_memory_access(address context,cfn<MemoryPermission,address> next) on cpu
    requires nonzero(next);
extern "C" bool declares_initialized_parameter(SignatureNode declaration,u64 index) on cpu;
enum CallbackSyntaxKind:u32 { Name=0; Explicit=1; Count=2; Invalid=3; };
struct CallbackSyntax { CallbackSyntaxKind kind; Text name; Slice types; };
extern "C" CallbackSyntax callback_syntax(StorageView store,Slice arguments) on cpu;

enum InterfaceTypeNeed:u32 { Bind=0; Match=1; Mismatch=2; };
struct InterfaceTypeCursor { u64 next; u32 matches; };
struct InterfaceTypeNode { TypeRef value; Span span; };
struct InterfaceTypeStep { InterfaceTypeCursor cursor; InterfaceTypeNeed need; InterfaceTypeNode left; InterfaceTypeNode right; };
extern "C" InterfaceTypeStep interface_type_step(InterfaceTypeCursor cursor,SignatureNode declared,
    SignatureNode implemented,u32 matches) on cpu;

enum RecordMember : u32 {
    Missing() = 0;
    Variant() = 1;
    Field(TypeRef) = 2;
};

extern "C" RecordMember record_member(SignatureNode record, address bytes, u64 length) on cpu;

struct CfnParameter {
    u32 access;
    Optional<TypeRef> type;
};

extern "C" CfnParameter cfn_parameter(SignatureNode formal) on cpu;

extern "C" bool type_mentions(SignatureNode type, address bytes, u64 length) on cpu;
// The caller keeps the original source nodes and resolved const values live.
extern "C" bool infer_const_count(SignatureNode type, address name, u64 length, u32 value,
    inout Optional<u32> inferred) on cpu;
extern "C" Optional<u32> infer_const_arguments(SignatureNode type, address name, u64 length,
    u64 first, address values, u64 count, inout Optional<u32> inferred) on cpu;

enum ParameterError:u32 { Valid=0; TypeName=1; EmptyConstDomain=2; ConstName=3; };
extern "C" ParameterError function_parameter_error(SignatureNode declaration) on cpu;
extern "C" ParameterError record_parameter_error(SignatureNode declaration) on cpu;

enum DeclaredArgumentForm:u32 { Ordinary=0; Dataset=1; Tile=2; Acceleration=3; Texture=4; };
extern "C" DeclaredArgumentForm declared_argument_form(SignatureNode type) on cpu;
struct CallParameterSource { u32 access; DeclaredArgumentForm form; Optional<ParamRef> concrete; };
extern "C" CallParameterSource call_parameter_source(SignatureNode declaration,u64 index) on cpu;

enum SignatureErrorKind:u32 {
    Valid=0;
    CAbi=1;
    OwnedResult=2;
    MissingTile=3;
    OwnedParameter=4;
    Acceleration=5;
    DatasetAccess=6;
    TextureAccess=7;
    TileAccess=8;
};
struct SignatureError {SignatureErrorKind kind;Span span;};

extern "C" SignatureError signature_error(SignatureNode declaration, u32 domain) on cpu;
