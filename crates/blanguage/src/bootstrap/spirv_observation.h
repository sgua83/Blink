module bootstrap.spirv_observation;
import bootstrap.bindings;

struct Words {
    address data;
    u64 count;
};
struct Text {
    address bytes;
    u64 count;
};
struct Observation {
    u64 cursor;
    u64 entry_count;
    BindingForest sets;
    u64 set_capacity;
};

enum OperandForm:u32 {
    Symbol=0; Id=1; Bits32=2; Bits64=3; String=4; ExtInteger=5; SpecOpcode=6;
};
struct Operand {
    Text kind;
    Text text;
    u64 number;
    OperandForm form;
};
enum DetailKind:u32 { None=0; Entry=1; Import=2; Extended=3; };
struct Detail {
    Text name;
    Text model;
    u32 first;
    u32 second;
    DetailKind kind;
};
struct Instruction {
    Text name;
    Detail detail;
    u64 operands;
    u32 type_id;
    u32 result_id;
    u32 has_type;
    u32 has_result;
};
struct Host {
    address context;
    address summary;
    address instructions;
    cfn<Operand,address,u64> operand;
    cfn<Text,address,u32> extension;
    cfn<void,address,address,u64> append;
};
enum Step:u32 { Complete=0; OperandExtent=1; OperandCoverage=2; };

// The grammar decoder receives the original words through this boundary.
extern "C" u64 complete_instruction_prefix(Words input) on cpu;
extern "C" void begin(inout Observation state,Words input,address output,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append);
extern "C" Step write_instruction(inout Observation state,Words input,Instruction inst,Host host) on cpu
    requires nonzero(host.operand) requires nonzero(host.extension) requires nonzero(host.append);
extern "C" void end(address output,Text instructions,cfn<void,address,address,u64> append) on cpu
    requires nonzero(append);
extern "C" void release(inout Observation state) on cpu;
