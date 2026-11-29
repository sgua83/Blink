module bootstrap.instance_domain;
import bootstrap.ast_storage;

struct InstanceDomains {
    address type_nodes;
    Slice types;
    address value_nodes;
    Slice values;
    address type_sizes;
    u64 type_count;
};

struct InstanceRow {
    address indices;
    address values;
};

struct InstanceCursor { u64 next_type; u32 open; u32 first_row; };
enum InstanceStep:u32 { Validate(Text)=0; Collect(u64)=1; Row()=2; Open()=3; Done()=4; };

// The source and each resolved family stay live for this expansion. The
// caller owns the finite row and consumes it before the next step.
extern "C" InstanceStep step(inout InstanceCursor cursor, InstanceDomains domains, InstanceRow row) on cpu;
extern "C" bool accepts_const(address nodes, Optional<Slice> choices, u32 value) on cpu;

struct NameBytes {
    address bytes;
    u64 length;
};

struct InstanceName {
    NameBytes base;
    address type_context;
    cfn<NameBytes,address> next_type;
    u64 type_count;
    address values;
    u64 value_count;
};

// Each emitted part is borrowed through the synchronous consumer call.
extern "C" bool emit_key(InstanceName name, address output, cfn<bool,address,NameBytes> append) on cpu
    requires nonzero(name.next_type) requires nonzero(append);
extern "C" bool matches_key(InstanceName name, NameBytes actual) on cpu requires nonzero(name.next_type);
