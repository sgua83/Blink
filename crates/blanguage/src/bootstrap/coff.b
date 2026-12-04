module bootstrap.coff;
import bootstrap.bindings;
import bootstrap.coff_format;

extern "C" address malloc(u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address allocation) on cpu from "ucrtbase.dll";
bool materialized_name(CoffSection section) on cpu {
    // LINK groups conventional sections by the name before the dollar suffix.
    return needs_body(section.flags,section.relocation_count)!=0 &&
        section.name_length>=4u64 && name_byte(section.name,0u64)==u8(46) &&
        name_byte(section.name,1u64)==u8(98) && name_byte(section.name,2u64)==u8(115) &&
        name_byte(section.name,3u64)==u8(115) &&
        (section.name_length==4u64 || name_byte(section.name,4u64)==u8(36));
}

void materialize_sections(CoffSource source,address data_name) on cpu {
    address names=unsafe_address(address_bits(data_name)+5u64);
    u64 i=0u64;
    while(i<source.section_count){
        CoffSection section=section_at(source.sections,i);
        if(materialized_name(section)){
            address name=data_name;
            if(section.name_length!=4u64){
                name=names;
                copy(name,0u64,data_name,5u64);
                copy(name,5u64,unsafe_address(address_bits(section.name)+4u64),section.name_length-4u64);
                names=unsafe_address(address_bits(names)+section.name_length+1u64);
            }
            section.name=name;
            section.name_length+=1u64;
        }
        if(needs_body(section.flags,section.relocation_count)!=0){
            section.flags=(section.flags&~128u64)|64u64;
        }
        section.uninitialized=u64(section.uninitialized!=0u64 && (section.flags&128u64)!=0u64);
        section_put(source.sections,i,section);
        i+=1u64;
    }
}

struct BindingStorage {address symbols;address nodes;};
struct BindingPlan {u64 symbols;u64 names_root;u64 imports_root;u32 error;};

void symbol_put(BindingStorage storage,u64 index,CoffSymbol value) on cpu {
    unsafe_position<CoffSymbol>(unsafe_address(address_bits(storage.symbols)+index*SYMBOL_BYTES))=value;
}
CoffSymbol symbol(BindingBytes name,u64 section,u64 value,u64 function,u64 external,u64 auxiliary,u64 owner,u64 generated,u64 source) on cpu {
    return CoffSymbol(name.bytes,name.length,section,value,function,external,auxiliary,owner,generated,source);
}
BindingPlan invalid_bindings(u32 error) on cpu {return BindingPlan(0u64,0u64,0u64,error);}
BindingPlan prepare_bindings(CoffSource source,CoffWork work,BindingStorage storage) on cpu
    requires nonzero(source.next_definition) {
    if(source.bound_count>32767u64){return invalid_bindings(7);}
    BindingBytes empty=BindingBytes(unsafe_address(0u64),0u64);
    BindingForest forest=BindingForest(storage.nodes,0u64,0u64,0u64);
    u64 i=0u64;
    while(i<source.bound_count){
        CoffSection section=section_at(source.sections,i);u64 j=0u64;
        while(j<section.associated_count){
            u64 child=unsafe_position<u64>(unsafe_address(address_bits(section.associated)+j*8u64));
            CoffSection value=section_at(source.sections,child);value.owner=i+1u64;section_put(source.sections,child,value);j+=1u64;
        }
        i+=1u64;
    }
    // The private COMDAT symbols follow all ordinary section symbols.
    u64 count=source.bound_count;u64 row=0u64;i=0u64;
    while(i<source.bound_count){
        CoffSection section=section_at(source.sections,i);section.symbol=row;section_put(source.sections,i,section);
        bool comdat=(section.flags&4096u64)!=0u64;
        u64 auxiliary=u64(comdat);
        symbol_put(storage,i,symbol(BindingBytes(section.name,section.name_length),i+1u64,0u64,0u64,0u64,auxiliary,section.owner,0u64,0u64));
        row+=1u64+auxiliary;
        if(comdat){
            u64 length=section_symbol_name_size(source.name,i);
            symbol_put(storage,count,symbol(BindingBytes(unsafe_address(0u64),length),i+1u64,0u64,0u64,0u64,0u64,0u64,1u64,i));
            count+=1u64;
        }
        i+=1u64;
    }
    row+=count-source.bound_count;
    i=0u64;
    while(i<source.definition_count){
        BindingDefinition value=source.next_definition(work.context);
        if(value.section>=32767u64){return invalid_bindings(7);}
        forest.names=insert_binding(forest,forest.names,BindingKey(value.name,empty),row,true).root;
        symbol_put(storage,count,symbol(value.name,value.section+1u64,value.value,value.function,1u64,0u64,0u64,0u64,0u64));
        count+=1u64;row+=1u64;i+=1u64;
    }
    i=0u64;
    while(i<source.bound_count){
        CoffSection section=section_at(source.sections,i);u64 j=0u64;
        while(j<section.relocation_count){
            BindingRelocation value=relocation_at(source.read_relocation,section.relocations,j);
            if(value.offset>4294967295u64){return invalid_bindings(8);}
            if(value.target==u16(2)){
                BindingKey key=BindingKey(value.dll,value.name);
                BindingInsert inserted=insert_binding(forest,forest.imports,key,0u64,false);forest.imports=inserted.root;
            }else if(value.target==u16(1) || value.value!=0){
                BindingKey key=reference_key(value);
                BindingInsert insertion=insert_binding(forest,forest.names,key,row,false);
                forest.names=insertion.root;
                if(insertion.inserted){
                    if(value.target==u16(0)){
                        CoffSection target=section_at(source.sections,value.section);
                        symbol_put(storage,count,symbol(BindingBytes(target.name,target.name_length),value.section+1u64,u64(value.value),0u64,0u64,0u64,0u64,0u64,0u64));
                    }else{
                        symbol_put(storage,count,symbol(value.name,0u64,0u64,1u64,1u64,0u64,0u64,0u64,0u64));
                    }
                    count+=1u64;row+=1u64;
                }
            }
            j+=1u64;
        }
        i+=1u64;
    }
    u64 at=first(forest,forest.imports);
    while(at!=0u64){
        BindingNode node=node_at(forest,at);
        u64 length=import_name_size(node.key.first,node.key.second);
        symbol_put(storage,count,symbol(BindingBytes(unsafe_address(0u64),length),0u64,0u64,1u64,1u64,0u64,0u64,3u64,at));
        if(work.imports!=address()&&!collect_import(work.imports,node.key)){
            return invalid_bindings(9);
        }
        node.value=row;node_put(forest,at,node);count+=1u64;row+=1u64;
        
        at=next(forest,at);
    }
    return BindingPlan(count,forest.names,forest.imports,0);
}

u32 consume_coff(CoffSource source,CoffWork work,BindingStorage storage) on cpu
    requires nonzero(source.next_definition) requires nonzero(work.consume) {
    BindingPlan bindings=prepare_bindings(source,work,storage);
    if(bindings.error!=0){return bindings.error;}
    CoffInput input=CoffInput(source.sections,source.section_count,storage.symbols,bindings.symbols);
    CoffLayout shape=layout(input);
    if(shape.error!=0){return shape.error;}
    CoffBindingSource binding=CoffBindingSource(source.name.bytes,source.name.length,source.sections,
        storage.nodes,bindings.names_root,bindings.imports_root,source.read_relocation);
    work.consume(work.context,CoffPlan(input,shape,binding));
    return 0;
}

u32 prepare_coff(CoffSource source,CoffWork work) on cpu
    requires nonzero(source.next_definition) requires nonzero(work.consume) {
    u64 references=source.definition_count;
    u64 name_bytes=0u64;
    u64 i=0u64;
    while(i<source.section_count){
        CoffSection section;
        if(source.next_section!=cfn<CoffSection,address>()){
            section=source.next_section(work.context);
            section_put(source.sections,i,section);
        }else{
            section=section_at(source.sections,i);
        }
        references+=section.relocation_count;
        if(materialized_name(section)){
            if(name_bytes==0u64){name_bytes=5u64;}
            if(section.name_length!=4u64){name_bytes+=section.name_length+1u64;}
        }
        i+=1u64;
    }

    u64 symbol_bytes=(2u64*source.bound_count+references)*size_of<CoffSymbol>();
    u64 node_bytes=references*size_of<BindingNode>();
    address memory=malloc(symbol_bytes+node_bytes+name_bytes);
    if(memory==address()){return 9;}
    address nodes=unsafe_address(address_bits(memory)+symbol_bytes);
    address data_name=unsafe_address(address_bits(nodes)+node_bytes);
    if(name_bytes!=0u64){unsafe_position<array<u8,5>>(data_name)=".data";}
    materialize_sections(source,data_name);
    u32 error=consume_coff(source,work,BindingStorage(memory,nodes));
    free(memory);
    return error;
}

extern "C" u32 with_output(CoffSource source,CoffWork work) on cpu
    requires nonzero(source.next_definition) requires nonzero(work.consume) {
    if(source.next_section==cfn<CoffSection,address>()){return prepare_coff(source,work);}
    address sections=malloc(source.section_count*size_of<CoffSection>());
    if(sections==address()){return 9;}
    CoffSource input=source;
    input.sections=sections;
    u32 error=prepare_coff(input,work);
    free(sections);
    return error;
}
