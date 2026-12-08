module bootstrap.ownership_release;
import bootstrap.ownership_payload;
import codec.type_layout;
enum Kind:u32 {Other=0;Owned=1;Data=2;};
enum State:u32 {Inactive=0;Owned=1;Conditional=2;};
enum Entry:u32 {Present=0;ErrorPosition=1;};
struct Cursor {u32 phase;u64 index;};
struct Step<T> {Cursor cursor;T need;};
enum Need:u32 {Conditional=0;Frame=1;Data=2;Load=3;Task=4;User=5;Unpack=6;Forget=7;Borrow=8;Recurse=9;ClearPlace=10;Variant=11;Complete=12;};
struct VariantFacts {u64 count;u32 known;};
enum VariantNeed:u32 {Condition=0;Outer=1;Unpack=2;Drop=3;Yes=4;Rest=5;Emit=6;Complete=7;};
enum UserNeed:u32 {Payload=0;MovableData=1;MovableTree=2;Argument=3;Instance=4;Invoke=5;Complete=6;};
extern "C" Cursor start() on cpu;
extern "C" Entry entry(u32 may_own,u32 pending,u32 stored_words) on cpu;
extern "C" Step<Need> step(Cursor state,address value,address owner,address ty,u32 placed,FieldHost fields) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part);
extern "C" Step<VariantNeed> variant_step(Cursor state,VariantFacts facts) on cpu;
extern "C" Step<UserNeed> user_step(Cursor state,address payload) on cpu;
