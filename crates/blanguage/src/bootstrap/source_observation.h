module bootstrap.source_observation;
import bootstrap.artifact_encoding;
import codec.ir_inspection;

enum SourceFactKind:u32 { Range=0; Definition=1; Declaration=2; Site=3; };

extern "C" void write_source_range(EncodedBytes source,u64 start,u64 end,ArtifactSink sink) on cpu
    requires nonzero(sink.append);
extern "C" void write_source_site_row(IrFields row,IrHost host,ArtifactSink sink) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append);
extern "C" void write_source_fact(SourceFactKind kind,address node,IrHost host,ArtifactSink sink) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(sink.append);
