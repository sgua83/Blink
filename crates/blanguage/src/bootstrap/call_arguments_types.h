module bootstrap.call_arguments_types;
import bootstrap.borrow_storage;
import bootstrap.ast_storage;
import bootstrap.signatures;

enum CallAccess:u32 {Value=0;Read=1;Write=2;InOut=3;Atomic=4;};
struct Parameter {CallAccess access;DeclaredArgumentForm form;Optional<ParamRef> concrete;};
struct Phase {u32 phase;};
struct BorrowOutputShape { BorrowEdgeGroup inputs; BorrowEdgeGroup calls; BorrowEdgeGroup reads; BorrowEdgeGroup sources; };
struct BorrowOutputKey { cfn<i32,address,address> compare; cfn<void,address,address> key; };
struct PartSlice { address data; usize count; usize stride; usize scalar_offset; usize word_offset; };

bool reads(CallAccess access) on cpu;
bool writes(CallAccess access) on cpu;
u32 part_word(PartSlice parts, usize slot) on cpu;
u32 part_scalar_size(PartSlice parts, usize slot) on cpu;
