module bootstrap.source_observation;
import bootstrap.build_digest;
import blink.text_core;

void wire_word(ArtifactSink sink,u64 word) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(word),8u64);
}

void wire_tag(ArtifactSink sink,u32 tag) on cpu requires nonzero(sink.append) {
    sink.append(sink.context,address_of(tag),4u64);
}

void wire_bool(ArtifactSink sink,bool present) on cpu requires nonzero(sink.append) {
    let tag=u8(present ? 1 : 0);
    sink.append(sink.context,address_of(tag),1u64);
}

void wire_text(ArtifactSink sink,EncodedBytes bytes) on cpu requires nonzero(sink.append) {
    wire_word(sink,bytes.length);
    sink.append(sink.context,bytes.data,bytes.length);
}

void wire_optional_text(ArtifactSink sink,EncodedBytes bytes,bool present) on cpu requires nonzero(sink.append) {
    wire_bool(sink,present);
    if(present){wire_text(sink,bytes);}
}

void wire_position(ArtifactSink sink,SourcePoint point) on cpu requires nonzero(sink.append) {
    wire_bool(sink,true);
    wire_word(sink,point.line);
    wire_word(sink,point.column);
}

void wire_range(ArtifactSink sink,EncodedBytes source,u64 start,u64 end,bool present) on cpu
    requires nonzero(sink.append) {
    wire_word(sink,start);
    wire_word(sink,end);
    if(present){
        let span=source_span(source.data,start,end);
        wire_position(sink,span.first);
        wire_position(sink,span.last);
    }else{
        wire_bool(sink,false);
        wire_bool(sink,false);
    }
}

void wire_definition(ArtifactSink sink,SourceFactDefinition definition) on cpu requires nonzero(sink.append) {
    wire_text(sink,definition.module_name);
    wire_text(sink,definition.name);
    wire_optional_text(sink,definition.path,definition.has_path!=0);
    array<u8,32> digest;
    let output=address_of(digest[0]);
    sha256(definition.source.data,definition.source.length,output);
    sink.append(sink.context,output,32u64);
    wire_word(sink,definition.source.length);
    wire_range(sink,definition.source,definition.start,definition.end,true);
    wire_tag(sink,definition.path_kind);
    wire_word(sink,definition.path_units.length);
    let width=definition.path_kind==0 ? 2u64 : 1u64;
    sink.append(sink.context,definition.path_units.data,definition.path_units.length*width);
}

void wire_link(ArtifactSink sink,SourceFactNode node,bool domain) on cpu requires nonzero(sink.append) {
    wire_bool(sink,node.has_source!=0);
    if(node.has_source!=0){wire_definition(sink,node.definition);}
    wire_optional_text(sink,node.instance,node.has_instance!=0);
    wire_range(sink,node.definition.source,node.start,node.end,node.has_source!=0);
    if(domain){
        wire_text(sink,node.target);
        wire_tag(sink,node.tag);
    }
}

extern "C" void capture_source_fact(SourceFactKind kind,SourceFactCapture input,ArtifactSink sink) on cpu
    requires nonzero(input.node) requires nonzero(sink.append) {
    let root=input.node(input.context,0,0u64);
    if(kind==SourceFactKind::Range){
        wire_range(sink,root.definition.source,root.start,root.end,root.has_source!=0);
        return;
    }
    wire_definition(sink,root.definition);
    if(kind==SourceFactKind::Definition){return;}
    if(kind==SourceFactKind::Declaration){
        wire_tag(sink,root.tag);
        return;
    }
    wire_optional_text(sink,root.instance,root.has_instance!=0);
    wire_tag(sink,root.tag);
    wire_word(sink,input.inlines);
    u64 index=0u64;
    while(index<input.inlines){
        wire_link(sink,input.node(input.context,1,index),false);
        index+=1u64;
    }
    wire_word(sink,input.domains);
    index=0u64;
    while(index<input.domains){
        wire_link(sink,input.node(input.context,2,index),true);
        index+=1u64;
    }
    wire_range(sink,root.definition.source,root.start,root.end,true);
}
