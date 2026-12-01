module bootstrap.spirv_observation;

struct Words { address data; u64 count; };
struct Text { address bytes; u64 count; };

struct Syntax {
    address operands;
    u64 count;
    Text name;
    u32 type_definition;
};
struct Logical { u32 kind; u32 quantifier; };
struct Parameter { u32 mask; u32 value; address operands; u64 count; };
struct Parameters { address rows; u64 count; };
struct Symbol { Text kind; Text name; };

struct Host {
    address context;
    address summary;
    address instructions;
    cfn<Syntax,address,u32> syntax;
    cfn<Logical,address,u64> logical;
    cfn<Symbol,address,u32,u32> symbol;
    cfn<Parameters,u32> parameters;
    cfn<Text,address,Text> utf8;
    cfn<Text,address,u32> extension;
    cfn<void,address,address,u64> append;
};

enum FaultKind:u32 {
    Success=0; ShortHeader=1; BadMagic=2; Endianness=3; Extent=4; ZeroWordCount=5;
    UnknownOpcode=6; ExpectedOperand=7; ExtraOperand=8; UnsupportedType=9;
    InvalidSpecOpcode=10; WordLimit=11; EndOfStream=12; InvalidSymbol=13;
    InvalidString=14;
};
struct Fault {
    FaultKind kind;
    u32 value;
    u64 word_offset;
    u64 byte_offset;
    u64 instruction;
    Text detail;
};

extern "C" Fault read_module(Words input,Host host) on cpu
    requires nonzero(host.syntax) requires nonzero(host.logical)
    requires nonzero(host.symbol) requires nonzero(host.parameters)
    requires nonzero(host.utf8) requires nonzero(host.extension) requires nonzero(host.append);
extern "C" void finish(address output,Text instructions,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
