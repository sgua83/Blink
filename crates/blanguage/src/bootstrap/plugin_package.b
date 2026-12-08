module bootstrap.plugin_package;
import bootstrap.plugin_json;
import blink.windows.path_core;

bool whitespace(u32 unit) on compute {
    return (unit>=9&&unit<=13)||unit==32||unit==0x85||unit==0xa0||unit==0x1680||
        (unit>=0x2000&&unit<=0x200a)||unit==0x2028||unit==0x2029||unit==0x202f||
        unit==0x205f||unit==0x3000;
}

bool has_author(UnitSpan units) on cpu {
    usize index=0u64;
    while (index<units.length) {
        if (!whitespace(u32(unit(units,index)))) { return true; }
        index+=1u64;
    }
    return false;
}

bool valid_name(UnitSpan units) on cpu {
    if (units.length==0u64) { return false; }
    if (units.length==1u64&&u32(unit(units,0u64))==46) { return false; }
    if (units.length==2u64&&u32(unit(units,0u64))==46&&u32(unit(units,1u64))==46) { return false; }
    if (units.length>=2u64&&u32(unit(units,1u64))==58&&
        ((u32(unit(units,0u64))>=65&&u32(unit(units,0u64))<=90)||(u32(unit(units,0u64))>=97&&u32(unit(units,0u64))<=122))) { return false; }
    usize index=0u64;
    while (index<units.length) {
        let value=u32(unit(units,index));
        if (value==0||value==47||value==92) { return false; }
        index+=1u64;
    }
    return true;
}

bool valid_version(UnitSpan units) on cpu {
    bool separator=false;
    bool component=false;
    usize index=0u64;
    while (index<units.length) {
        let value=u32(unit(units,index));
        if (value==46) {
            if (separator||!component) { return false; }
            separator=true;
            component=false;
        } else {
            if (value<48||value>57) { return false; }
            component=true;
        }
        index+=1u64;
    }
    return separator&&component;
}

result<PluginDescription,ManifestError> read_description(JsonText text) on cpu {
    let root=document(text);
    if (root.kind!=JsonKind::Object) { return Err(ManifestError::Description()); }
    JsonValue missing=JsonValue(JsonKind::Invalid,root.first,root.first);
    JsonValue format=missing;
    JsonValue schema_field=missing;
    JsonValue name=missing;
    JsonValue author=missing;
    JsonValue version=missing;
    JsonValue artifacts=missing;
    usize at=root.first+1u64;
    while (at<root.end-1u64) {
        let field=next_member(text,at);
        if (equal_ascii(text,field.name,"format")) { format=field.value; }
        else if (equal_ascii(text,field.name,"schema")) { schema_field=field.value; }
        else if (equal_ascii(text,field.name,"name")) { name=field.value; }
        else if (equal_ascii(text,field.name,"author")) { author=field.value; }
        else if (equal_ascii(text,field.name,"version")) { version=field.value; }
        else if (equal_ascii(text,field.name,"artifacts")) { artifacts=field.value; }
    }
    if (!equal_ascii(text,format,"blink.plugin")) { return Err(ManifestError::Description()); }
    if (artifacts.kind!=JsonKind::Array) { return Err(ManifestError::Artifacts()); }

    match (unsigned_value(text,schema_field)) {
        Ok(schema) {
            if (schema!=2u64) { return Err(ManifestError::Description()); }

            let identity=name;
            match (string_units(text,identity)) {
                Ok(decoded_name) {
                    let valid=valid_name(UnitSpan(decoded_name.name,decoded_name.units));
                    release_native_path(decoded_name);
                    if (!valid) { return Err(ManifestError::Identity()); }
                }
                Err(code) { return Err(code==8 ? ManifestError::System(code) : ManifestError::Identity()); }
            }
            match (string_units(text,author)) {
                Ok(decoded_author) {
                    let valid=has_author(UnitSpan(decoded_author.name,decoded_author.units));
                    release_native_path(decoded_author);
                    if (!valid) { return Err(ManifestError::Identity()); }
                }
                Err(code) { return Err(code==8 ? ManifestError::System(code) : ManifestError::Identity()); }
            }
            match (string_units(text,version)) {
                Ok(units) {
                    let valid=valid_version(UnitSpan(units.name,units.units));
                    release_native_path(units);
                    if (!valid) { return Err(ManifestError::Identity()); }
                }
                Err(code) { return Err(code==8 ? ManifestError::System(code) : ManifestError::Identity()); }
            }
            return Ok(PluginDescription(identity,version,artifacts));
        }
        Err(_) { return Err(ManifestError::Description()); }
    }
}

PluginArtifact read_artifact(JsonText text,JsonValue element) on cpu {
    JsonValue missing=JsonValue(JsonKind::Invalid,element.first,element.first);
    PluginArtifact artifact=PluginArtifact(missing,missing,missing,missing);
    if (element.kind!=JsonKind::Object) { return artifact; }
    usize at=element.first+1u64;
    while (at<element.end-1u64) {
        let field=next_member(text,at);
        if (equal_ascii(text,field.name,"kind")) { artifact.kind=field.value; }
        else if (equal_ascii(text,field.name,"target")) { artifact.target=field.value; }
        else if (equal_ascii(text,field.name,"path")) { artifact.path=field.value; }
        else if (equal_ascii(text,field.name,"requires")) { artifact.requires=field.value; }
    }
    return artifact;
}

array<u16,N> artifact_units<const N:u32>(read array<u8,N> name) on cpu {
    array<u16,N> units;
    for (index in 0..N) { units[index]=u16(name[index]); }
    return units;
}

PluginArtifact next_artifact<const K:u32,const T:u32>(JsonText text,JsonValue artifacts,inout usize at,
    read array<u8,K> kind,read array<u8,T> target) on cpu {
    let kind_units=artifact_units(kind);
    let target_units=artifact_units(target);
    let expected_kind=UnitSpan(address_of(kind_units),u64(K));
    let expected_target=UnitSpan(address_of(target_units),u64(T));
    while (at<artifacts.end-1u64) {
        let current=read_artifact(text,next_element(text,at));
        if (equal_units(text,current.kind,expected_kind)&&equal_units(text,current.target,expected_target)) {
            return current;
        }
    }
    let missing=JsonValue(JsonKind::Invalid,at,at);
    return PluginArtifact(missing,missing,missing,missing);
}

result<PluginArtifact,ManifestError> select_artifact<const K:u32,const T:u32>(JsonText text,PluginDescription package,
    read array<u8,K> kind,read array<u8,T> target) on cpu {
    usize at=package.artifacts.first+1u64;
    let selected=next_artifact(text,package.artifacts,at,kind,target);
    if (selected.kind.kind==JsonKind::Invalid) { return Err(ManifestError::Entry()); }
    let second=next_artifact(text,package.artifacts,at,kind,target);
    if (second.kind.kind!=JsonKind::Invalid) { return Err(ManifestError::Repeated()); }
    return Ok(selected);
}

result<PluginArtifact,ManifestError> select_native_host_archive(JsonText text,PluginDescription package) on cpu {
    return select_artifact(text,package,"native-host-library","windows-x64");
}
