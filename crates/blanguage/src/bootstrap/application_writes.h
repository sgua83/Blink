module bootstrap.application_writes;
import bootstrap.application_snapshot;
import bootstrap.ir_dataflow;
import codec.ir_dataflow;

extern "C" u32 application_writes_local(SnapshotSource source, RegisterHost host,
    cfn<u32,address,address,usize> local_call, address first_item, usize slot) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(local_call);

extern "C" u32 application_writes_indexed(SnapshotSource source, RegisterHost host,
    cfn<u32,address,address,u32,u32> indexed_call, address first_item, Node read_source, u32 word, u32 width) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) requires nonzero(indexed_call);

extern "C" u32 application_condition_writes(Span code, usize slot, u32 has_slot, Host ir, address context,
    cfn<u32,address,address> call_overlaps) on cpu
    requires nonzero(ir.inspect) requires nonzero(call_overlaps);

extern "C" address application_stored_position(Span code, SnapshotSource source, RegisterHost host,
    u32 word, u32 scalar, StoredDatasetFrame frame, address index_context,
    cfn<u32,address,usize> matches) on cpu
    requires nonzero(host.ir.inspect) requires nonzero(host.block)
    requires nonzero(host.writes_local) requires nonzero(host.loop_effects)
    requires nonzero(host.writes_load) requires nonzero(matches);

struct StoredWriteQuery {
    SnapshotSource source;
    RegisterHost host;
    Node target_source;
    u32 word;
    u32 scalar;
    u32 width;
    cfn<u32,address,address,u32,u32> indexed_call;
    cfn<u32,address,Span> writes_only_refs;
};

extern "C" void application_stored_write_paths(Span code, StoredWriteQuery query, address context,
    cfn<u32,address,u32,usize> control, cfn<void,address,u32,usize> write) on cpu
    requires nonzero(query.host.ir.inspect) requires nonzero(query.host.block)
    requires nonzero(query.host.writes_local) requires nonzero(query.host.loop_effects)
    requires nonzero(query.host.writes_load) requires nonzero(query.indexed_call)
    requires nonzero(query.writes_only_refs) requires nonzero(control) requires nonzero(write);

extern "C" void application_iteration_interference(Span code, StoredWriteQuery query, address context,
    cfn<u32,address,u32,usize> branch, cfn<void,address,u32,usize> record) on cpu
    requires nonzero(query.host.ir.inspect) requires nonzero(query.host.block)
    requires nonzero(query.host.writes_local) requires nonzero(query.host.loop_effects)
    requires nonzero(query.host.writes_load) requires nonzero(query.indexed_call)
    requires nonzero(query.writes_only_refs) requires nonzero(branch) requires nonzero(record);
