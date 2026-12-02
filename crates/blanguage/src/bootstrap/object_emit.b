module bootstrap.object_emit;
import bootstrap.x64_instruction;
import bootstrap.unwind;
import bootstrap.bindings;

extern "C" address realloc(address storage,u64 bytes) on cpu from "ucrtbase.dll";
extern "C" void free(address storage) on cpu from "ucrtbase.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";
extern "C" void RtlMoveMemory(address output,address input,usize bytes) on cpu from "KERNEL32.dll";

extern "C" NativeFunctionPlan function_sections(usize text,u32 end,u32 unwind,address record) on cpu {
    if(unwind==0){
        return NativeFunctionPlan(0x60501020,0x40301040,0u64,0u64,RuntimeFunctionFields(0,0,0,0));
    }
    return NativeFunctionPlan(0x60501020,0x40301040,text+1u64,text+2u64,runtime_function(end,record));
}

BindingBytes empty_helper_name() on cpu {return BindingBytes(address(),0u64);}

void helper_import(address context,HelperHost host,usize field,u32 tail,BindingBytes dll,BindingBytes name) on cpu
    requires nonzero(host.patch) {
    host.patch(context,HelperPatch(field,4,HelperTarget::Import,tail,0u64,dll,name));
}

u8 helper_name_byte(BindingBytes bytes,u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(bytes.bytes)+index));
}

bool indexed_helper<const N:u32>(BindingBytes value,read array<u8,N> prefix) on cpu {
    if(value.length<=u64(N)){return false;}
    for(index in 0..N){
        if(helper_name_byte(value,u64(index))!=prefix[index]){return false;}
    }
    u64 at=u64(N);
    if(helper_name_byte(value,at)==u8(43)){at+=1u64;}
    if(at==value.length){return false;}
    u64 index=0u64;
    while(at<value.length){
        u8 digit=helper_name_byte(value,at);
        if(digit<u8(48)||digit>u8(57)){return false;}
        let next=u64(digit-u8(48));
        if(index>(18446744073709551615u64-next)/10u64){return false;}
        index=index*10u64+next;
        at+=1u64;
    }
    return true;
}

HelperShape startup_helper(usize section,address context,HelperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) {
    let output=host.reserve(context,17,12);
    let image=application_entry(output.code);
    let operation=Operation(u8(image.prolog),u8(0),u16(1),image.frame);
    let unwind=u32(unwind_write(address_of(operation),1u64,u8(image.prolog),output.unwind));
    let empty=empty_helper_name();
    let plan=function_sections(section,image.length,1,output.record);
    host.patch(context,HelperPatch(usize(image.main_field),4,HelperTarget::Section,0,plan.xdata+1u64,empty,empty));
    array<u8,12> kernel="KERNEL32.dll";
    array<u8,11> exit_name="ExitProcess";
    helper_import(context,host,usize(image.exit_field),0,BindingBytes(address_of(kernel[0]),12u64),
        BindingBytes(address_of(exit_name[0]),11u64));
    return HelperShape(image.length,unwind,image.frame,plan);
}

HelperShape printer_helper(u32 scalar,usize section,address context,HelperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) {
    let output=host.reserve(context,224,12);
    let image=print_helper(scalar,output.code,output.unwind);
    if(image.create_locale!=0){
        array<u8,12> ucrt="ucrtbase.dll";
        array<u8,14> create="_create_locale";
        array<u8,23> format="__stdio_common_vsprintf";
        array<u8,12> release="_free_locale";
        let dll=BindingBytes(address_of(ucrt[0]),12u64);
        helper_import(context,host,usize(image.create_locale),0,dll,BindingBytes(address_of(create[0]),14u64));
        helper_import(context,host,usize(image.format),0,dll,BindingBytes(address_of(format[0]),23u64));
        helper_import(context,host,usize(image.free_locale),0,dll,BindingBytes(address_of(release[0]),12u64));
    }
    array<u8,12> kernel="KERNEL32.dll";
    array<u8,12> stdout="GetStdHandle";
    array<u8,9> write="WriteFile";
    let dll=BindingBytes(address_of(kernel[0]),12u64);
    helper_import(context,host,usize(image.stdout_handle),0,dll,BindingBytes(address_of(stdout[0]),12u64));
    helper_import(context,host,usize(image.write),0,dll,BindingBytes(address_of(write[0]),9u64));
    return HelperShape(image.length,image.unwind_length,image.local,
        function_sections(section,image.length,1,output.record));
}

HelperShape transfer_helper(HelperInput input,address context,HelperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) {
    let output=host.reserve(context,6,0);
    let image=import_transfer(true,output.code);
    let original=input.symbol.second;
    BindingBytes name=original;
    address renamed=address();
    if(bytes_compare(input.symbol.first,input.runtime)==i32(0)){
        array<u8,15> allocate="blink_allocate_";
        array<u8,10> run="blink_run_";
        array<u8,15> complete="blink_complete_";
        if(indexed_helper(original,allocate)||indexed_helper(original,run)||indexed_helper(original,complete)){
            let prefix=input.prefix;
            let suffix=unsafe_address(address_bits(original.bytes)+6u64);
            let suffix_length=original.length-6u64;
            let length=prefix.length+1u64+suffix_length;
            renamed=realloc(address(),length);
            if(renamed==address()){abort();}
            RtlMoveMemory(renamed,prefix.bytes,prefix.length);
            unsafe_position<u8>(unsafe_address(address_bits(renamed)+prefix.length))=u8(95);
            RtlMoveMemory(unsafe_address(address_bits(renamed)+prefix.length+1u64),suffix,suffix_length);
            name=BindingBytes(renamed,length);
        }
    }
    helper_import(context,host,usize(image.field),1,input.symbol.first,name);
    if(renamed!=address()){free(renamed);}
    return HelperShape(u32(image.length),0,0,function_sections(input.section,0,0,output.record));
}

HelperShape generate_helper(HelperInput input,address context,HelperHost host) on cpu
    requires nonzero(host.reserve) requires nonzero(host.patch) {
    if(input.kind==HelperKind::Print){return printer_helper(input.scalar,input.section,context,host);}
    return transfer_helper(input,context,host);
}

void clear_bound_address(address code,usize offset) on cpu {
    for(byte in 0..8){
        unsafe_position<u8>(unsafe_address(address_bits(code)+offset+u64(byte)))=u8(0);
    }
}

NativeObjectBody emit_object_body(address context,u32 entry,NativeObjectBodyHost host) on cpu
    requires nonzero(host.inspect) requires nonzero(host.emit) {
    let body=host.inspect(context,entry);
    if(body.ready!=0){
        array<u8,12> record;
        let bytes=unsafe_address(address_bits(address_of(record[0])));
        let plan=function_sections(body.section,body.end,1,bytes);
        host.emit(context,entry,bytes,plan);
    }
    return body;
}

extern "C" NativeObjectAssembly assemble_native_object(address context, usize functions, usize factories,
    u32 application, address helper_output, HelperHost helper, NativeObjectBodyHost host) on cpu
    requires nonzero(helper.reserve) requires nonzero(helper.patch)
    requires nonzero(host.startup) requires nonzero(host.inspect) requires nonzero(host.emit)
    requires nonzero(host.factory) {
    NativeObjectAssembly assembly=NativeObjectAssembly(0u64,0,1);
    if(application!=0) {
        let entry_code=startup_helper(0u64,helper_output,helper);
        host.startup(context,helper_output,entry_code);
        let entry=emit_object_body(context,1,host);
        if(entry.ready==0) { return NativeObjectAssembly(0u64,0,0); }
        assembly.stack_bytes=entry.stack_bytes;
    }
    usize first_factory=functions-factories;
    usize index=0u64;
    while(index<functions) {
        let body=emit_object_body(context,0,host);
        if(body.ready==0) { return NativeObjectAssembly(0u64,0,0); }
        assembly.stack_bytes=max(assembly.stack_bytes,body.stack_bytes);
        if(index>=first_factory) {
            if(index==first_factory) { assembly.first_factory_frame=body.frame; }
            host.factory(context,(index-first_factory)*size_of<u64>(),u16(1),body.section);
        }
        index+=1u64;
    }
    return assembly;
}

usize emit_native_helpers(BindingForest forest, u64 root, address context, HelperKind kind,
    usize first_section, address helper_output, BindingBytes prefix, BindingBytes runtime, NativeObjectFixupHost host) on cpu
    requires nonzero(host.helper.reserve) requires nonzero(host.helper.patch) requires nonzero(host.publish) {
    usize section=first_section;
    u64 at = first(forest, root);
    while (at != 0u64) {
        BindingNode node = node_at(forest, at);
        u32 scalar = kind == HelperKind::Print ? u32(helper_name_byte(node.key.first, 0u64)) : 0;
        let shape = generate_helper(HelperInput(kind, scalar, section, node.key, prefix, runtime), helper_output, host.helper);
        host.publish(context, helper_output, unsafe_address(node.value), shape);
        node.value = section;
        node_put(forest, at, node);
        section = shape.sections.xdata == 0u64 ? section+1u64 : shape.sections.xdata+1u64;
        at = next(forest, at);
    }
    return section;
}

NativeObjectCall next_direct_call(address context, usize source, NativeObjectImage image,
    inout usize call, NativeObjectFixupHost host) on cpu
    requires nonzero(host.call_site) requires nonzero(host.record_call) {
    while (call < image.calls) {
        NativeObjectCall site = host.call_site(context, source, call);
        call += 1u64;
        if (site.direct) { return site; }
        host.record_call(context, image.frame, 0u64, false);
    }
    return NativeObjectCall(0u64, false);
}

extern "C" address bind_native_object_fixups(address context, usize images, usize section, address helper_output,
    BindingBytes prefix, BindingBytes runtime,
    NativeObjectFixupHost host) on cpu
    requires nonzero(host.image) requires nonzero(host.field)
    requires nonzero(host.call_site) requires nonzero(host.record_call)
    requires nonzero(host.helper.reserve) requires nonzero(host.helper.patch)
    requires nonzero(host.publish) requires nonzero(host.function)
    requires nonzero(host.section) requires nonzero(host.symbol) {
    BindingForest forest = BindingForest(unsafe_address(0u64), 0u64, 0u64, 0u64);
    usize capacity = 0u64;
    usize source = 0u64;
    while (source < images) {
        NativeObjectImage image = host.image(context, source);
        usize index = 0u64;
        while (index < image.fields) {
            NativeObjectField field = host.field(context, source, index);
            if (field.kind != NativeTargetKind::Function) {
                bool print = field.kind == NativeTargetKind::Print;
                u64 root = print ? forest.names : forest.imports;
                if (forest.count != capacity || find(forest, root, field.key) == 0u64) {
                    if (forest.count == capacity) {
                        capacity = capacity == 0u64 ? 4u64 : capacity * 2u64;
                        forest.nodes = realloc(forest.nodes, capacity * size_of<BindingNode>());
                        if (address_bits(forest.nodes) == 0u64) { abort(); }
                    }
                    root = insert_binding(forest, root, field.key, address_bits(field.target), false).root;
                    if (print) { forest.names = root; }
                    else { forest.imports = root; }
                }
            }
            index += 1u64;
        }
        source += 1u64;
    }
    // The original COFF order is scalar printers, then DLL and symbol names.
    let first_import=emit_native_helpers(forest, forest.names, context, HelperKind::Print, section, helper_output, prefix, runtime, host);
    emit_native_helpers(forest, forest.imports, context, HelperKind::Thunk, first_import, helper_output, prefix, runtime, host);

    address missing = unsafe_address(0u64);
    BindingBytes first_missing = BindingBytes(missing, 0u64);
    source = 0u64;
    while (source < images) {
        NativeObjectImage image = host.image(context, source);
        usize call = 0u64;
        NativeObjectCall site = next_direct_call(context, source, image, call, host);
        usize index = 0u64;
        while (index < image.fields) {
            NativeObjectField field = host.field(context, source, index);
            if (site.direct && site.offset == field.offset) {
                host.record_call(context, image.frame, index, true);
                site = next_direct_call(context, source, image, call, host);
            }
            if (field.kind == NativeTargetKind::Function) {
                NativeObjectPlace place = host.function(context, field.target);
                if (place.binding == NativeTargetBinding::Local) {
                    clear_bound_address(image.code, field.offset);
                    host.section(context, image.section, field.offset, u16(1), place.section);
                } else if (place.binding == NativeTargetBinding::Import) {
                    host.symbol(context, image.section, field.offset, u16(1), field.target);
                } else if (address_bits(missing) == 0u64 || bytes_compare(field.key.first, first_missing) < 0) {
                    missing = field.target;
                    first_missing = field.key.first;
                }
            } else {
                u64 root = field.kind == NativeTargetKind::Print ? forest.names : forest.imports;
                u64 bound_section = node_at(forest, find(forest, root, field.key)).value;
                clear_bound_address(image.code, field.offset);
                host.section(context, image.section, field.offset, u16(1), bound_section);
            }
            index += 1u64;
        }
        source += 1u64;
    }
    free(forest.nodes);
    return missing;
}
