module bootstrap.spirv_observation_format;
import bootstrap.spirv_observation_catalog;
import bootstrap.bindings;

enum OperandForm:u32 { Symbol=0; Id=1; Bits32=2; Bits64=3; String=4; ExtInteger=5; SpecOpcode=6; Mask=7; };
struct Operand { Text kind; Text text; u64 number; OperandForm form; };
struct Detail { Text name; Text model; u32 first; u32 second; };
struct Instruction { Text name; u32 type_id; u32 result_id; u32 has_type; u32 has_result; };
struct Sink {
    address output;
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
    u64 utf8_index;
};
struct Utf8 { u64 index; u32 length; bool invalid; };

const u64 HEADER_WORDS = 5u64;
const u32 SPIRV_MAGIC = 0x07230203;

u64 string_words(u64 count) on cpu;
Fault problem(FaultKind kind, u64 start, u64 at, u64 ordinal) on cpu;
BindingKey id_key(Words input, u64 index) on cpu;
void append_text(Sink out, Text value) on cpu requires nonzero(out.append);
void decimal(Sink out, u64 value) on cpu requires nonzero(out.append);
void quoted_bits(Sink out, u64 value, u64 width) on cpu requires nonzero(out.append);
void escaped_text(Sink out, Text value) on cpu requires nonzero(out.append);
void quoted(Sink out, Text value) on cpu requires nonzero(out.append);
void optional_text(Sink out, Text value) on cpu requires nonzero(out.append);
void optional_id(Sink out, u32 value, u32 present) on cpu requires nonzero(out.append);
void words(Sink out, Words input, u64 first, u64 count) on cpu requires nonzero(out.append);
void begin(Words input, Sink out) on cpu requires nonzero(out.append);
void write_operand(Sink out, Words input, u64 start, u64 length, Catalog catalog, Operand operand)
    on cpu requires nonzero(out.append);
void write_operation(Sink out, Words input, u64 start, u64 length, Instruction inst)
    on cpu requires nonzero(out.append);
void write_entry(Sink out, Words input, u64 start, u64 first, u64 end, Detail detail, u64 entries)
    on cpu requires nonzero(out.append);
void write_extension(Sink out, Words input, u64 first, Detail detail, BindingForest sets, Catalog catalog)
    on cpu requires nonzero(out.append);
Utf8 utf8_status(Text text) on cpu;
void format_fault(Sink out, Fault fault) on cpu requires nonzero(out.append);
void impl_finish(address output, Text instructions, cfn<void,address,address,u64> append)
    on cpu requires nonzero(append);
