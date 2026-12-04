module bootstrap.spirv_observation;
import spirv.scan_roles;

extern "C" void abort() on cpu from "ucrtbase.dll";
import bootstrap.bindings;
import bootstrap.spirv_catalog;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address memory,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";

struct Observation {
    u64 cursor;
    u64 entry_count;
    BindingForest sets;
    u64 set_capacity;
};
enum OperandForm:u32 { Symbol=0; Id=1; Bits32=2; Bits64=3; String=4; ExtInteger=5; SpecOpcode=6; Mask=7; };
struct Operand { Text kind; Text text; u64 number; OperandForm form; };
struct Detail { Text name; Text model; u32 first; u32 second; };
struct Instruction { Text name; u32 type_id; u32 result_id; u32 has_type; u32 has_result; };

struct Sink {
    address output;
    cfn<void,address,address,u64> append;
};

address at(address bytes, u64 offset) on cpu {
    return unsafe_address(address_bits(bytes) + offset);
}

address word_location(Words input, u64 index) on cpu {
    return at(input.data, index * 4u64);
}

u32 word(Words input, u64 index) on cpu {
    return unsafe_position<u32>(word_location(input, index));
}

struct Catalog {
    address names;
    address opcodes;
    address logicals;
    address kinds;
    address symbols;
    address selectors;
    address parameters;
    address extensions;
};
struct Syntax {
    u64 first;
    u64 count;
    Text name;
    bool type_definition;
};
struct Logical { u32 kind; u32 quantifier; };
struct NamedKind {
    Text name;
    u64 symbols;
    u64 count;
    u32 mask;
    u64 selectors;
    u64 selector_count;
};

u32 catalog_word(address data,u64 index) on cpu {
    return unsafe_position<u32>(at(data,index * 4u64));
}

Text catalog_text(Catalog catalog,u32 token) on cpu {
    if (token == 0) { return Text(address(),0u64); }
    return Text(at(catalog.names,u64(token & 0x00ffffff)),u64(token >> 24));
}

u64 catalog_row(address data,u64 width,u64 count,u32 value) on cpu {
    u64 low = 0u64;
    u64 high = count;
    while (low < high) {
        u64 middle = low + (high - low) / 2u64;
        u32 found = catalog_word(data,middle * width);
        if (found == value) { return middle; }
        if (found < value) { low = middle + 1u64; }
        else { high = middle; }
    }
    return count;
}

Syntax syntax_for(Catalog catalog,u32 opcode) on cpu {
    u64 count = u64(SPIRV_OPCODE_COUNT);
    u64 row = catalog_row(catalog.opcodes,3u64,count,opcode);
    if (row == count) { return Syntax(0u64,0u64,Text(address(),0u64),false); }
    u32 name = catalog_word(catalog.opcodes,row * 3u64 + 1u64);
    u32 span = catalog_word(catalog.opcodes,row * 3u64 + 2u64);
    return Syntax(u64((span & 0x7fffffff) >> 8),u64(span & 255),catalog_text(catalog,name),
        (span & 0x80000000) != 0);
}

Logical logical_at(Catalog catalog,Syntax syntax,u64 index) on cpu {
    u16 word = unsafe_position<u16>(at(catalog.logicals,(syntax.first + index) * 2u64));
    return Logical(u32(word & u16(255)),u32(word >> 8));
}

NamedKind named_kind(Catalog catalog,u32 kind) on cpu {
    u64 first = u64(kind - 32) * 4u64;
    u32 name = catalog_word(catalog.kinds,first);
    u32 symbols = catalog_word(catalog.kinds,first + 1u64);
    u32 mask = catalog_word(catalog.kinds,first + 2u64);
    u32 selectors = catalog_word(catalog.kinds,first + 3u64);
    return NamedKind(catalog_text(catalog,name),u64(symbols >> 10),u64(symbols & 1023),
        mask,u64(selectors >> 8),u64(selectors & 255));
}

Text enum_name(Catalog catalog,NamedKind kind,u32 value) on cpu {
    address rows = at(catalog.symbols,kind.symbols * 8u64);
    u64 row = catalog_row(rows,2u64,kind.count,value);
    if (row == kind.count) { return Text(address(),0u64); }
    return catalog_text(catalog,catalog_word(rows,row * 2u64 + 1u64));
}

Text extension_name(Catalog catalog,u32 value) on cpu {
    u64 count = u64(SPIRV_GLSL_COUNT);
    u64 row = catalog_row(catalog.extensions,2u64,count,value);
    if (row == count) { return Text(address(),0u64); }
    return catalog_text(catalog,catalog_word(catalog.extensions,row * 2u64 + 1u64));
}

u32 base64_value(u32 character) on cpu {
    if (character >= 97) { return character - 71; }
    if (character >= 65) { return character - 65; }
    if (character >= 48) { return character + 4; }
    return character == 43 ? 62 : 63;
}

void unpack_block<const N:u32>(address data,read array<u8,N> packed) on cpu {
    address source = address_of(packed[0]);
    u64 input = 0u64;
    u64 output = 0u64;
    while (input < u64(N)) {
        u32 first = u32(unsafe_position<u8>(at(source,input)));
        u32 second = u32(unsafe_position<u8>(at(source,input + 1u64)));
        u32 third = u32(unsafe_position<u8>(at(source,input + 2u64)));
        u32 fourth = u32(unsafe_position<u8>(at(source,input + 3u64)));
        u32 bits = (base64_value(first) << 18) | (base64_value(second) << 12) |
            (base64_value(third) << 6) | base64_value(fourth);
        unsafe_position<u8>(at(data,output)) = u8(bits >> 16);
        unsafe_position<u8>(at(data,output + 1u64)) = u8((bits >> 8) & 255);
        unsafe_position<u8>(at(data,output + 2u64)) = u8(bits & 255);
        input += 4u64;
        output += 3u64;
    }
}

void unpack_page_0(address data) on cpu {
    unpack_block(at(data,0u64),SPIRV_PACK_0);
    unpack_block(at(data,180u64),SPIRV_PACK_1);
    unpack_block(at(data,360u64),SPIRV_PACK_2);
    unpack_block(at(data,540u64),SPIRV_PACK_3);
    unpack_block(at(data,720u64),SPIRV_PACK_4);
    unpack_block(at(data,900u64),SPIRV_PACK_5);
    unpack_block(at(data,1080u64),SPIRV_PACK_6);
    unpack_block(at(data,1260u64),SPIRV_PACK_7);
    unpack_block(at(data,1440u64),SPIRV_PACK_8);
    unpack_block(at(data,1620u64),SPIRV_PACK_9);
    unpack_block(at(data,1800u64),SPIRV_PACK_10);
    unpack_block(at(data,1980u64),SPIRV_PACK_11);
}

void unpack_page_1(address data) on cpu {
    unpack_block(at(data,2160u64),SPIRV_PACK_12);
    unpack_block(at(data,2340u64),SPIRV_PACK_13);
    unpack_block(at(data,2520u64),SPIRV_PACK_14);
    unpack_block(at(data,2700u64),SPIRV_PACK_15);
    unpack_block(at(data,2880u64),SPIRV_PACK_16);
    unpack_block(at(data,3060u64),SPIRV_PACK_17);
    unpack_block(at(data,3240u64),SPIRV_PACK_18);
    unpack_block(at(data,3420u64),SPIRV_PACK_19);
    unpack_block(at(data,3600u64),SPIRV_PACK_20);
    unpack_block(at(data,3780u64),SPIRV_PACK_21);
    unpack_block(at(data,3960u64),SPIRV_PACK_22);
    unpack_block(at(data,4140u64),SPIRV_PACK_23);
}

void unpack_page_2(address data) on cpu {
    unpack_block(at(data,4320u64),SPIRV_PACK_24);
    unpack_block(at(data,4500u64),SPIRV_PACK_25);
    unpack_block(at(data,4680u64),SPIRV_PACK_26);
    unpack_block(at(data,4860u64),SPIRV_PACK_27);
    unpack_block(at(data,5040u64),SPIRV_PACK_28);
    unpack_block(at(data,5220u64),SPIRV_PACK_29);
    unpack_block(at(data,5400u64),SPIRV_PACK_30);
    unpack_block(at(data,5580u64),SPIRV_PACK_31);
    unpack_block(at(data,5760u64),SPIRV_PACK_32);
    unpack_block(at(data,5940u64),SPIRV_PACK_33);
    unpack_block(at(data,6120u64),SPIRV_PACK_34);
    unpack_block(at(data,6300u64),SPIRV_PACK_35);
}

void unpack_page_3(address data) on cpu {
    unpack_block(at(data,6480u64),SPIRV_PACK_36);
    unpack_block(at(data,6660u64),SPIRV_PACK_37);
    unpack_block(at(data,6840u64),SPIRV_PACK_38);
    unpack_block(at(data,7020u64),SPIRV_PACK_39);
    unpack_block(at(data,7200u64),SPIRV_PACK_40);
    unpack_block(at(data,7380u64),SPIRV_PACK_41);
    unpack_block(at(data,7560u64),SPIRV_PACK_42);
    unpack_block(at(data,7740u64),SPIRV_PACK_43);
    unpack_block(at(data,7920u64),SPIRV_PACK_44);
    unpack_block(at(data,8100u64),SPIRV_PACK_45);
    unpack_block(at(data,8280u64),SPIRV_PACK_46);
    unpack_block(at(data,8460u64),SPIRV_PACK_47);
}

void unpack_page_4(address data) on cpu {
    unpack_block(at(data,8640u64),SPIRV_PACK_48);
    unpack_block(at(data,8820u64),SPIRV_PACK_49);
    unpack_block(at(data,9000u64),SPIRV_PACK_50);
    unpack_block(at(data,9180u64),SPIRV_PACK_51);
    unpack_block(at(data,9360u64),SPIRV_PACK_52);
    unpack_block(at(data,9540u64),SPIRV_PACK_53);
    unpack_block(at(data,9720u64),SPIRV_PACK_54);
    unpack_block(at(data,9900u64),SPIRV_PACK_55);
    unpack_block(at(data,10080u64),SPIRV_PACK_56);
    unpack_block(at(data,10260u64),SPIRV_PACK_57);
    unpack_block(at(data,10440u64),SPIRV_PACK_58);
    unpack_block(at(data,10620u64),SPIRV_PACK_59);
}

void unpack_page_5(address data) on cpu {
    unpack_block(at(data,10800u64),SPIRV_PACK_60);
    unpack_block(at(data,10980u64),SPIRV_PACK_61);
    unpack_block(at(data,11160u64),SPIRV_PACK_62);
    unpack_block(at(data,11340u64),SPIRV_PACK_63);
    unpack_block(at(data,11520u64),SPIRV_PACK_64);
    unpack_block(at(data,11700u64),SPIRV_PACK_65);
    unpack_block(at(data,11880u64),SPIRV_PACK_66);
    unpack_block(at(data,12060u64),SPIRV_PACK_67);
    unpack_block(at(data,12240u64),SPIRV_PACK_68);
    unpack_block(at(data,12420u64),SPIRV_PACK_69);
    unpack_block(at(data,12600u64),SPIRV_PACK_70);
    unpack_block(at(data,12780u64),SPIRV_PACK_71);
}

void unpack_page_6(address data) on cpu {
    unpack_block(at(data,12960u64),SPIRV_PACK_72);
    unpack_block(at(data,13140u64),SPIRV_PACK_73);
    unpack_block(at(data,13320u64),SPIRV_PACK_74);
    unpack_block(at(data,13500u64),SPIRV_PACK_75);
    unpack_block(at(data,13680u64),SPIRV_PACK_76);
    unpack_block(at(data,13860u64),SPIRV_PACK_77);
    unpack_block(at(data,14040u64),SPIRV_PACK_78);
    unpack_block(at(data,14220u64),SPIRV_PACK_79);
    unpack_block(at(data,14400u64),SPIRV_PACK_80);
    unpack_block(at(data,14580u64),SPIRV_PACK_81);
    unpack_block(at(data,14760u64),SPIRV_PACK_82);
    unpack_block(at(data,14940u64),SPIRV_PACK_83);
}

void unpack_page_7(address data) on cpu {
    unpack_block(at(data,15120u64),SPIRV_PACK_84);
    unpack_block(at(data,15300u64),SPIRV_PACK_85);
    unpack_block(at(data,15480u64),SPIRV_PACK_86);
    unpack_block(at(data,15660u64),SPIRV_PACK_87);
    unpack_block(at(data,15840u64),SPIRV_PACK_88);
    unpack_block(at(data,16020u64),SPIRV_PACK_89);
    unpack_block(at(data,16200u64),SPIRV_PACK_90);
    unpack_block(at(data,16380u64),SPIRV_PACK_91);
    unpack_block(at(data,16560u64),SPIRV_PACK_92);
    unpack_block(at(data,16740u64),SPIRV_PACK_93);
    unpack_block(at(data,16920u64),SPIRV_PACK_94);
    unpack_block(at(data,17100u64),SPIRV_PACK_95);
}

void unpack_page_8(address data) on cpu {
    unpack_block(at(data,17280u64),SPIRV_PACK_96);
    unpack_block(at(data,17460u64),SPIRV_PACK_97);
    unpack_block(at(data,17640u64),SPIRV_PACK_98);
    unpack_block(at(data,17820u64),SPIRV_PACK_99);
    unpack_block(at(data,18000u64),SPIRV_PACK_100);
    unpack_block(at(data,18180u64),SPIRV_PACK_101);
    unpack_block(at(data,18360u64),SPIRV_PACK_102);
    unpack_block(at(data,18540u64),SPIRV_PACK_103);
    unpack_block(at(data,18720u64),SPIRV_PACK_104);
    unpack_block(at(data,18900u64),SPIRV_PACK_105);
    unpack_block(at(data,19080u64),SPIRV_PACK_106);
    unpack_block(at(data,19260u64),SPIRV_PACK_107);
}

void unpack_page_9(address data) on cpu {
    unpack_block(at(data,19440u64),SPIRV_PACK_108);
    unpack_block(at(data,19620u64),SPIRV_PACK_109);
    unpack_block(at(data,19800u64),SPIRV_PACK_110);
    unpack_block(at(data,19980u64),SPIRV_PACK_111);
    unpack_block(at(data,20160u64),SPIRV_PACK_112);
    unpack_block(at(data,20340u64),SPIRV_PACK_113);
    unpack_block(at(data,20520u64),SPIRV_PACK_114);
    unpack_block(at(data,20700u64),SPIRV_PACK_115);
    unpack_block(at(data,20880u64),SPIRV_PACK_116);
    unpack_block(at(data,21060u64),SPIRV_PACK_117);
    unpack_block(at(data,21240u64),SPIRV_PACK_118);
    unpack_block(at(data,21420u64),SPIRV_PACK_119);
}

void unpack_page_10(address data) on cpu {
    unpack_block(at(data,21600u64),SPIRV_PACK_120);
    unpack_block(at(data,21780u64),SPIRV_PACK_121);
    unpack_block(at(data,21960u64),SPIRV_PACK_122);
    unpack_block(at(data,22140u64),SPIRV_PACK_123);
    unpack_block(at(data,22320u64),SPIRV_PACK_124);
    unpack_block(at(data,22500u64),SPIRV_PACK_125);
    unpack_block(at(data,22680u64),SPIRV_PACK_126);
    unpack_block(at(data,22860u64),SPIRV_PACK_127);
    unpack_block(at(data,23040u64),SPIRV_PACK_128);
    unpack_block(at(data,23220u64),SPIRV_PACK_129);
    unpack_block(at(data,23400u64),SPIRV_PACK_130);
    unpack_block(at(data,23580u64),SPIRV_PACK_131);
}

void unpack_page_11(address data) on cpu {
    unpack_block(at(data,23760u64),SPIRV_PACK_132);
    unpack_block(at(data,23940u64),SPIRV_PACK_133);
    unpack_block(at(data,24120u64),SPIRV_PACK_134);
    unpack_block(at(data,24300u64),SPIRV_PACK_135);
    unpack_block(at(data,24480u64),SPIRV_PACK_136);
    unpack_block(at(data,24660u64),SPIRV_PACK_137);
    unpack_block(at(data,24840u64),SPIRV_PACK_138);
    unpack_block(at(data,25020u64),SPIRV_PACK_139);
    unpack_block(at(data,25200u64),SPIRV_PACK_140);
    unpack_block(at(data,25380u64),SPIRV_PACK_141);
    unpack_block(at(data,25560u64),SPIRV_PACK_142);
    unpack_block(at(data,25740u64),SPIRV_PACK_143);
}

void unpack_page_12(address data) on cpu {
    unpack_block(at(data,25920u64),SPIRV_PACK_144);
    unpack_block(at(data,26100u64),SPIRV_PACK_145);
    unpack_block(at(data,26280u64),SPIRV_PACK_146);
    unpack_block(at(data,26460u64),SPIRV_PACK_147);
    unpack_block(at(data,26640u64),SPIRV_PACK_148);
    unpack_block(at(data,26820u64),SPIRV_PACK_149);
    unpack_block(at(data,27000u64),SPIRV_PACK_150);
    unpack_block(at(data,27180u64),SPIRV_PACK_151);
    unpack_block(at(data,27360u64),SPIRV_PACK_152);
    unpack_block(at(data,27540u64),SPIRV_PACK_153);
    unpack_block(at(data,27720u64),SPIRV_PACK_154);
    unpack_block(at(data,27900u64),SPIRV_PACK_155);
}

void unpack_page_13(address data) on cpu {
    unpack_block(at(data,28080u64),SPIRV_PACK_156);
    unpack_block(at(data,28260u64),SPIRV_PACK_157);
    unpack_block(at(data,28440u64),SPIRV_PACK_158);
    unpack_block(at(data,28620u64),SPIRV_PACK_159);
    unpack_block(at(data,28800u64),SPIRV_PACK_160);
    unpack_block(at(data,28980u64),SPIRV_PACK_161);
    unpack_block(at(data,29160u64),SPIRV_PACK_162);
    unpack_block(at(data,29340u64),SPIRV_PACK_163);
    unpack_block(at(data,29520u64),SPIRV_PACK_164);
    unpack_block(at(data,29700u64),SPIRV_PACK_165);
    unpack_block(at(data,29880u64),SPIRV_PACK_166);
    unpack_block(at(data,30060u64),SPIRV_PACK_167);
}

void unpack_page_14(address data) on cpu {
    unpack_block(at(data,30240u64),SPIRV_PACK_168);
    unpack_block(at(data,30420u64),SPIRV_PACK_169);
    unpack_block(at(data,30600u64),SPIRV_PACK_170);
    unpack_block(at(data,30780u64),SPIRV_PACK_171);
    unpack_block(at(data,30960u64),SPIRV_PACK_172);
    unpack_block(at(data,31140u64),SPIRV_PACK_173);
    unpack_block(at(data,31320u64),SPIRV_PACK_174);
    unpack_block(at(data,31500u64),SPIRV_PACK_175);
    unpack_block(at(data,31680u64),SPIRV_PACK_176);
    unpack_block(at(data,31860u64),SPIRV_PACK_177);
    unpack_block(at(data,32040u64),SPIRV_PACK_178);
    unpack_block(at(data,32220u64),SPIRV_PACK_179);
}

void unpack_page_15(address data) on cpu {
    unpack_block(at(data,32400u64),SPIRV_PACK_180);
    unpack_block(at(data,32580u64),SPIRV_PACK_181);
    unpack_block(at(data,32760u64),SPIRV_PACK_182);
    unpack_block(at(data,32940u64),SPIRV_PACK_183);
    unpack_block(at(data,33120u64),SPIRV_PACK_184);
    unpack_block(at(data,33300u64),SPIRV_PACK_185);
    unpack_block(at(data,33480u64),SPIRV_PACK_186);
    unpack_block(at(data,33660u64),SPIRV_PACK_187);
    unpack_block(at(data,33840u64),SPIRV_PACK_188);
    unpack_block(at(data,34020u64),SPIRV_PACK_189);
    unpack_block(at(data,34200u64),SPIRV_PACK_190);
    unpack_block(at(data,34380u64),SPIRV_PACK_191);
}

void unpack_page_16(address data) on cpu {
    unpack_block(at(data,34560u64),SPIRV_PACK_192);
    unpack_block(at(data,34740u64),SPIRV_PACK_193);
    unpack_block(at(data,34920u64),SPIRV_PACK_194);
    unpack_block(at(data,35100u64),SPIRV_PACK_195);
    unpack_block(at(data,35280u64),SPIRV_PACK_196);
    unpack_block(at(data,35460u64),SPIRV_PACK_197);
    unpack_block(at(data,35640u64),SPIRV_PACK_198);
    unpack_block(at(data,35820u64),SPIRV_PACK_199);
    unpack_block(at(data,36000u64),SPIRV_PACK_200);
    unpack_block(at(data,36180u64),SPIRV_PACK_201);
    unpack_block(at(data,36360u64),SPIRV_PACK_202);
    unpack_block(at(data,36540u64),SPIRV_PACK_203);
}

void unpack_page_17(address data) on cpu {
    unpack_block(at(data,36720u64),SPIRV_PACK_204);
    unpack_block(at(data,36900u64),SPIRV_PACK_205);
    unpack_block(at(data,37080u64),SPIRV_PACK_206);
    unpack_block(at(data,37260u64),SPIRV_PACK_207);
    unpack_block(at(data,37440u64),SPIRV_PACK_208);
    unpack_block(at(data,37620u64),SPIRV_PACK_209);
    unpack_block(at(data,37800u64),SPIRV_PACK_210);
    unpack_block(at(data,37980u64),SPIRV_PACK_211);
    unpack_block(at(data,38160u64),SPIRV_PACK_212);
    unpack_block(at(data,38340u64),SPIRV_PACK_213);
    unpack_block(at(data,38520u64),SPIRV_PACK_214);
    unpack_block(at(data,38700u64),SPIRV_PACK_215);
}

void unpack_page_18(address data) on cpu {
    unpack_block(at(data,38880u64),SPIRV_PACK_216);
    unpack_block(at(data,39060u64),SPIRV_PACK_217);
    unpack_block(at(data,39240u64),SPIRV_PACK_218);
    unpack_block(at(data,39420u64),SPIRV_PACK_219);
    unpack_block(at(data,39600u64),SPIRV_PACK_220);
    unpack_block(at(data,39780u64),SPIRV_PACK_221);
    unpack_block(at(data,39960u64),SPIRV_PACK_222);
    unpack_block(at(data,40140u64),SPIRV_PACK_223);
    unpack_block(at(data,40320u64),SPIRV_PACK_224);
    unpack_block(at(data,40500u64),SPIRV_PACK_225);
    unpack_block(at(data,40680u64),SPIRV_PACK_226);
    unpack_block(at(data,40860u64),SPIRV_PACK_227);
}

void unpack_page_19(address data) on cpu {
    unpack_block(at(data,41040u64),SPIRV_PACK_228);
    unpack_block(at(data,41220u64),SPIRV_PACK_229);
    unpack_block(at(data,41400u64),SPIRV_PACK_230);
    unpack_block(at(data,41580u64),SPIRV_PACK_231);
    unpack_block(at(data,41760u64),SPIRV_PACK_232);
    unpack_block(at(data,41940u64),SPIRV_PACK_233);
    unpack_block(at(data,42120u64),SPIRV_PACK_234);
    unpack_block(at(data,42300u64),SPIRV_PACK_235);
    unpack_block(at(data,42480u64),SPIRV_PACK_236);
    unpack_block(at(data,42660u64),SPIRV_PACK_237);
    unpack_block(at(data,42840u64),SPIRV_PACK_238);
    unpack_block(at(data,43020u64),SPIRV_PACK_239);
}

void unpack_page_20(address data) on cpu {
    unpack_block(at(data,43200u64),SPIRV_PACK_240);
    unpack_block(at(data,43380u64),SPIRV_PACK_241);
    unpack_block(at(data,43560u64),SPIRV_PACK_242);
    unpack_block(at(data,43740u64),SPIRV_PACK_243);
    unpack_block(at(data,43920u64),SPIRV_PACK_244);
    unpack_block(at(data,44100u64),SPIRV_PACK_245);
    unpack_block(at(data,44280u64),SPIRV_PACK_246);
    unpack_block(at(data,44460u64),SPIRV_PACK_247);
    unpack_block(at(data,44640u64),SPIRV_PACK_248);
    unpack_block(at(data,44820u64),SPIRV_PACK_249);
    unpack_block(at(data,45000u64),SPIRV_PACK_250);
    unpack_block(at(data,45180u64),SPIRV_PACK_251);
}

void unpack_page_21(address data) on cpu {
    unpack_block(at(data,45360u64),SPIRV_PACK_252);
    unpack_block(at(data,45540u64),SPIRV_PACK_253);
    unpack_block(at(data,45720u64),SPIRV_PACK_254);
    unpack_block(at(data,45900u64),SPIRV_PACK_255);
    unpack_block(at(data,46080u64),SPIRV_PACK_256);
    unpack_block(at(data,46260u64),SPIRV_PACK_257);
    unpack_block(at(data,46440u64),SPIRV_PACK_258);
    unpack_block(at(data,46620u64),SPIRV_PACK_259);
    unpack_block(at(data,46800u64),SPIRV_PACK_260);
    unpack_block(at(data,46980u64),SPIRV_PACK_261);
    unpack_block(at(data,47160u64),SPIRV_PACK_262);
    unpack_block(at(data,47340u64),SPIRV_PACK_263);
}

void unpack_page_22(address data) on cpu {
    unpack_block(at(data,47520u64),SPIRV_PACK_264);
    unpack_block(at(data,47700u64),SPIRV_PACK_265);
    unpack_block(at(data,47880u64),SPIRV_PACK_266);
    unpack_block(at(data,48060u64),SPIRV_PACK_267);
    unpack_block(at(data,48240u64),SPIRV_PACK_268);
    unpack_block(at(data,48420u64),SPIRV_PACK_269);
    unpack_block(at(data,48600u64),SPIRV_PACK_270);
    unpack_block(at(data,48780u64),SPIRV_PACK_271);
    unpack_block(at(data,48960u64),SPIRV_PACK_272);
    unpack_block(at(data,49140u64),SPIRV_PACK_273);
    unpack_block(at(data,49320u64),SPIRV_PACK_274);
    unpack_block(at(data,49500u64),SPIRV_PACK_275);
}

void unpack_page_23(address data) on cpu {
    unpack_block(at(data,49680u64),SPIRV_PACK_276);
    unpack_block(at(data,49860u64),SPIRV_PACK_277);
    unpack_block(at(data,50040u64),SPIRV_PACK_278);
    unpack_block(at(data,50220u64),SPIRV_PACK_279);
    unpack_block(at(data,50400u64),SPIRV_PACK_280);
    unpack_block(at(data,50580u64),SPIRV_PACK_281);
    unpack_block(at(data,50760u64),SPIRV_PACK_282);
    unpack_block(at(data,50940u64),SPIRV_PACK_283);
    unpack_block(at(data,51120u64),SPIRV_PACK_284);
    unpack_block(at(data,51300u64),SPIRV_PACK_285);
    unpack_block(at(data,51480u64),SPIRV_PACK_286);
    unpack_block(at(data,51660u64),SPIRV_PACK_287);
}

void unpack_page_24(address data) on cpu {
    unpack_block(at(data,51840u64),SPIRV_PACK_288);
    unpack_block(at(data,52020u64),SPIRV_PACK_289);
    unpack_block(at(data,52200u64),SPIRV_PACK_290);
    unpack_block(at(data,52380u64),SPIRV_PACK_291);
    unpack_block(at(data,52560u64),SPIRV_PACK_292);
    unpack_block(at(data,52740u64),SPIRV_PACK_293);
    unpack_block(at(data,52920u64),SPIRV_PACK_294);
    unpack_block(at(data,53100u64),SPIRV_PACK_295);
    unpack_block(at(data,53280u64),SPIRV_PACK_296);
    unpack_block(at(data,53460u64),SPIRV_PACK_297);
    unpack_block(at(data,53640u64),SPIRV_PACK_298);
    unpack_block(at(data,53820u64),SPIRV_PACK_299);
}

void unpack_page_25(address data) on cpu {
    unpack_block(at(data,54000u64),SPIRV_PACK_300);
    unpack_block(at(data,54180u64),SPIRV_PACK_301);
    unpack_block(at(data,54360u64),SPIRV_PACK_302);
    unpack_block(at(data,54540u64),SPIRV_PACK_303);
    unpack_block(at(data,54720u64),SPIRV_PACK_304);
    unpack_block(at(data,54900u64),SPIRV_PACK_305);
    unpack_block(at(data,55080u64),SPIRV_PACK_306);
    unpack_block(at(data,55260u64),SPIRV_PACK_307);
    unpack_block(at(data,55440u64),SPIRV_PACK_308);
    unpack_block(at(data,55620u64),SPIRV_PACK_309);
    unpack_block(at(data,55800u64),SPIRV_PACK_310);
    unpack_block(at(data,55980u64),SPIRV_PACK_311);
}

void unpack_page_26(address data) on cpu {
    unpack_block(at(data,56160u64),SPIRV_PACK_312);
    unpack_block(at(data,56340u64),SPIRV_PACK_313);
    unpack_block(at(data,56520u64),SPIRV_PACK_314);
    unpack_block(at(data,56700u64),SPIRV_PACK_315);
    unpack_block(at(data,56880u64),SPIRV_PACK_316);
    unpack_block(at(data,57060u64),SPIRV_PACK_317);
    unpack_block(at(data,57240u64),SPIRV_PACK_318);
    unpack_block(at(data,57420u64),SPIRV_PACK_319);
    unpack_block(at(data,57600u64),SPIRV_PACK_320);
    unpack_block(at(data,57780u64),SPIRV_PACK_321);
    unpack_block(at(data,57960u64),SPIRV_PACK_322);
    unpack_block(at(data,58140u64),SPIRV_PACK_323);
}

void unpack_page_27(address data) on cpu {
    unpack_block(at(data,58320u64),SPIRV_PACK_324);
    unpack_block(at(data,58500u64),SPIRV_PACK_325);
    unpack_block(at(data,58680u64),SPIRV_PACK_326);
    unpack_block(at(data,58860u64),SPIRV_PACK_327);
    unpack_block(at(data,59040u64),SPIRV_PACK_328);
    unpack_block(at(data,59220u64),SPIRV_PACK_329);
    unpack_block(at(data,59400u64),SPIRV_PACK_330);
    unpack_block(at(data,59580u64),SPIRV_PACK_331);
    unpack_block(at(data,59760u64),SPIRV_PACK_332);
    unpack_block(at(data,59940u64),SPIRV_PACK_333);
    unpack_block(at(data,60120u64),SPIRV_PACK_334);
    unpack_block(at(data,60300u64),SPIRV_PACK_335);
}

void unpack_page_28(address data) on cpu {
    unpack_block(at(data,60480u64),SPIRV_PACK_336);
    unpack_block(at(data,60660u64),SPIRV_PACK_337);
    unpack_block(at(data,60840u64),SPIRV_PACK_338);
    unpack_block(at(data,61020u64),SPIRV_PACK_339);
    unpack_block(at(data,61200u64),SPIRV_PACK_340);
    unpack_block(at(data,61380u64),SPIRV_PACK_341);
    unpack_block(at(data,61560u64),SPIRV_PACK_342);
    unpack_block(at(data,61740u64),SPIRV_PACK_343);
    unpack_block(at(data,61920u64),SPIRV_PACK_344);
    unpack_block(at(data,62100u64),SPIRV_PACK_345);
    unpack_block(at(data,62280u64),SPIRV_PACK_346);
    unpack_block(at(data,62460u64),SPIRV_PACK_347);
}

void unpack_page_29(address data) on cpu {
    unpack_block(at(data,62640u64),SPIRV_PACK_348);
    unpack_block(at(data,62820u64),SPIRV_PACK_349);
    unpack_block(at(data,63000u64),SPIRV_PACK_350);
    unpack_block(at(data,63180u64),SPIRV_PACK_351);
    unpack_block(at(data,63360u64),SPIRV_PACK_352);
    unpack_block(at(data,63540u64),SPIRV_PACK_353);
    unpack_block(at(data,63720u64),SPIRV_PACK_354);
    unpack_block(at(data,63900u64),SPIRV_PACK_355);
    unpack_block(at(data,64080u64),SPIRV_PACK_356);
    unpack_block(at(data,64260u64),SPIRV_PACK_357);
    unpack_block(at(data,64440u64),SPIRV_PACK_358);
    unpack_block(at(data,64620u64),SPIRV_PACK_359);
}

void unpack_page_30(address data) on cpu {
    unpack_block(at(data,64800u64),SPIRV_PACK_360);
    unpack_block(at(data,64980u64),SPIRV_PACK_361);
    unpack_block(at(data,65160u64),SPIRV_PACK_362);
    unpack_block(at(data,65340u64),SPIRV_PACK_363);
    unpack_block(at(data,65520u64),SPIRV_PACK_364);
    unpack_block(at(data,65700u64),SPIRV_PACK_365);
    unpack_block(at(data,65880u64),SPIRV_PACK_366);
    unpack_block(at(data,66060u64),SPIRV_PACK_367);
    unpack_block(at(data,66240u64),SPIRV_PACK_368);
    unpack_block(at(data,66420u64),SPIRV_PACK_369);
    unpack_block(at(data,66600u64),SPIRV_PACK_370);
    unpack_block(at(data,66780u64),SPIRV_PACK_371);
}

void unpack_page_31(address data) on cpu {
    unpack_block(at(data,66960u64),SPIRV_PACK_372);
    unpack_block(at(data,67140u64),SPIRV_PACK_373);
    unpack_block(at(data,67320u64),SPIRV_PACK_374);
    unpack_block(at(data,67500u64),SPIRV_PACK_375);
    unpack_block(at(data,67680u64),SPIRV_PACK_376);
    unpack_block(at(data,67860u64),SPIRV_PACK_377);
    unpack_block(at(data,68040u64),SPIRV_PACK_378);
    unpack_block(at(data,68220u64),SPIRV_PACK_379);
    unpack_block(at(data,68400u64),SPIRV_PACK_380);
    unpack_block(at(data,68580u64),SPIRV_PACK_381);
    unpack_block(at(data,68760u64),SPIRV_PACK_382);
    unpack_block(at(data,68940u64),SPIRV_PACK_383);
}

void unpack_page_32(address data) on cpu {
    unpack_block(at(data,69120u64),SPIRV_PACK_384);
}

void unpack_catalog(address data) on cpu {
    unpack_page_0(data);
    unpack_page_1(data);
    unpack_page_2(data);
    unpack_page_3(data);
    unpack_page_4(data);
    unpack_page_5(data);
    unpack_page_6(data);
    unpack_page_7(data);
    unpack_page_8(data);
    unpack_page_9(data);
    unpack_page_10(data);
    unpack_page_11(data);
    unpack_page_12(data);
    unpack_page_13(data);
    unpack_page_14(data);
    unpack_page_15(data);
    unpack_page_16(data);
    unpack_page_17(data);
    unpack_page_18(data);
    unpack_page_19(data);
    unpack_page_20(data);
    unpack_page_21(data);
    unpack_page_22(data);
    unpack_page_23(data);
    unpack_page_24(data);
    unpack_page_25(data);
    unpack_page_26(data);
    unpack_page_27(data);
    unpack_page_28(data);
    unpack_page_29(data);
    unpack_page_30(data);
    unpack_page_31(data);
    unpack_page_32(data);
}

enum FaultKind:u32 {
    Success=0; ShortHeader=1; BadMagic=2; Endianness=3; Extent=4; ZeroWordCount=5;
    UnknownOpcode=6; ExpectedOperand=7; ExtraOperand=8; UnsupportedType=9;
    InvalidSpecOpcode=10; WordLimit=11; EndOfStream=12; InvalidSymbol=13;
    InvalidString=14;
};
struct Fault {
    FaultKind kind;
    u32 value;
    u64 word_offset;
    u64 byte_offset;
    u64 instruction;
    Text detail;
    u64 utf8_index;
};

const u64 HEADER_WORDS = 5u64;
const u32 SPIRV_MAGIC = 0x07230203;

void literal<const N:u32>(Sink out, read array<u8,N> value) on cpu requires nonzero(out.append) {
    out.append(out.output, address_of(value[0]), u64(N));
}

void append_text(Sink out, Text value) on cpu requires nonzero(out.append) {
    if (value.count != 0u64) { out.append(out.output, value.bytes, value.count); }
}

void decimal(Sink out, u64 value) on cpu requires nonzero(out.append) {
    array<u8,20> digits;
    address base = address_of(digits[0]);
    u64 start = 20u64;
    u64 number = value;
    while (start == 20u64 || number != 0u64) {
        start -= 1u64;
        unsafe_position<u8>(at(base, start)) = u8(48u64 + number % 10u64);
        number /= 10u64;
    }
    out.append(out.output, at(base, start), 20u64 - start);
}

u8 hex_digit(u64 value) on cpu {
    return u8(value < 10u64 ? value + 48u64 : value + 87u64);
}

void quoted_bits(Sink out, u64 value, u64 width) on cpu requires nonzero(out.append) {
    array<u8,20> digits;
    address base = address_of(digits[0]);
    digits[0] = u8(34);
    digits[1] = u8(48);
    digits[2] = u8(120);
    u64 left = width;
    u64 bits = value;
    while (left != 0u64) {
        left -= 1u64;
        unsafe_position<u8>(at(base, 3u64 + left)) = hex_digit(bits & 15u64);
        bits >>= 4;
    }
    unsafe_position<u8>(at(base, 3u64 + width)) = u8(34);
    out.append(out.output, base, 4u64 + width);
}

void escaped_byte(Sink out, u8 value) on cpu requires nonzero(out.append) {
    if (value == u8(34)) { literal(out, "\\\""); }
    else if (value == u8(92)) { literal(out, "\\\\"); }
    else if (value == u8(10)) { literal(out, "\\n"); }
    else if (value == u8(13)) { literal(out, "\\r"); }
    else if (value == u8(9)) { literal(out, "\\t"); }
    else {
        array<u8,6> escaped = array<u8,6>(u8(92),u8(117),u8(48),u8(48),
            hex_digit(u64(value) >> 4),hex_digit(u64(value) & 15u64));
        out.append(out.output, address_of(escaped[0]), 6u64);
    }
}

void escaped_text(Sink out, Text value) on cpu requires nonzero(out.append) {
    u64 first = 0u64;
    u64 index = 0u64;
    while (index < value.count) {
        u8 byte = unsafe_position<u8>(at(value.bytes,index));
        if (byte == u8(34) || byte == u8(92) || byte < u8(32)) {
            append_text(out, Text(at(value.bytes,first), index - first));
            escaped_byte(out, byte);
            first = index + 1u64;
        }
        index += 1u64;
    }
    append_text(out, Text(at(value.bytes,first), value.count - first));
}

void quoted(Sink out, Text value) on cpu requires nonzero(out.append) {
    literal(out, "\"");
    escaped_text(out,value);
    literal(out, "\"");
}

void optional_text(Sink out, Text value) on cpu requires nonzero(out.append) {
    if (value.bytes == address()) { literal(out, "null"); }
    else { quoted(out, value); }
}

void optional_id(Sink out, u32 value, u32 present) on cpu requires nonzero(out.append) {
    if (present == 0) { literal(out, "null"); }
    else { decimal(out, u64(value)); }
}

void words(Sink out, Words input, u64 first, u64 count) on cpu requires nonzero(out.append) {
    literal(out, "[");
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { literal(out, ","); }
        decimal(out, u64(word(input, first + index)));
        index += 1u64;
    }
    literal(out, "]");
}

void begin(Words input, Sink out) on cpu requires nonzero(out.append) {
    literal(out, "{\"kind\":\"spirv_module\",\"representation\":\"spirv_intermediate\",\"endianness\":\"little\",\"word_count\":");
    decimal(out, input.count);
    literal(out, ",\"byte_length\":");
    decimal(out, input.count * 4u64);
    literal(out, ",\"header\":{\"words\":");
    words(out,input,0u64,HEADER_WORDS);
    literal(out, ",\"magic\":");
    quoted_bits(out,u64(word(input,0u64)),8u64);
    literal(out, ",\"version_word\":");
    quoted_bits(out,u64(word(input,1u64)),8u64);
    literal(out, ",\"generator\":");
    decimal(out,u64(word(input,2u64)));
    literal(out, ",\"id_bound\":");
    decimal(out,u64(word(input,3u64)));
    literal(out, ",\"schema\":");
    decimal(out,u64(word(input,4u64)));
    literal(out, "},\"entry_points\":[");
}

u64 string_words(u64 count) on cpu {
    return (count + 4u64) / 4u64;
}

void detail_operand(Sink out,Catalog catalog,Operand operand) on cpu requires nonzero(out.append) {
    if (operand.form == OperandForm::Id) {
        literal(out, ",\"id\":");
        decimal(out,operand.number);
    } else if (operand.form == OperandForm::Bits32 || operand.form == OperandForm::Bits64) {
        literal(out, ",\"bits\":");
        quoted_bits(out,operand.number,operand.form == OperandForm::Bits32 ? 8u64 : 16u64);
    } else if (operand.form == OperandForm::String) {
        literal(out, ",\"string\":");
        quoted(out,operand.text);
    } else if (operand.form == OperandForm::ExtInteger) {
        literal(out, ",\"value\":");
        decimal(out,operand.number);
    } else if (operand.form == OperandForm::SpecOpcode) {
        literal(out, ",\"opcode\":");
        decimal(out,operand.number);
    } else {
        literal(out, ",\"symbolic\":\"");
        escaped_text(out,operand.kind);
        literal(out,"(");
        if (operand.form == OperandForm::Mask) { write_mask(out,catalog,operand); }
        else { escaped_text(out,operand.text); }
        literal(out,")\"");
    }
}

void write_operand(Sink out, Words input, u64 start,u64 length,Catalog catalog,Operand operand)
    on cpu requires nonzero(out.append) {
    literal(out, "{\"kind\":");
    quoted(out,operand.kind);
    literal(out, ",\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"word_count\":");
    decimal(out,length);
    literal(out, ",\"words\":");
    words(out,input,start,length);
    detail_operand(out,catalog,operand);
    literal(out, "}");
}

void write_operation(Sink out, Words input, u64 start, u64 length, Instruction inst)
    on cpu requires nonzero(out.append) {
    if (start != HEADER_WORDS) { literal(out, ","); }
    literal(out, "{\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"offset_bytes\":");
    decimal(out,start * 4u64);
    literal(out, ",\"word_count\":");
    decimal(out,length);
    literal(out, ",\"words\":");
    words(out,input,start,length);
    literal(out, ",\"opcode\":");
    decimal(out,u64(word(input,start) & 65535));
    literal(out, ",\"name\":");
    quoted(out,inst.name);
    literal(out, ",\"result_type_id\":");
    optional_id(out,inst.type_id,inst.has_type);
    literal(out, ",\"result_id\":");
    optional_id(out,inst.result_id,inst.has_result);
    literal(out, ",\"operands\":[");
}

void write_entry(Sink out, Words input, u64 start,u64 first,u64 end, Detail detail, u64 entries)
    on cpu requires nonzero(out.append) {
    if (entries != 0u64) { literal(out, ","); }
    literal(out, "{\"offset_words\":");
    decimal(out,start);
    literal(out, ",\"execution_model\":");
    decimal(out,u64(detail.first));
    literal(out, ",\"execution_model_name\":");
    quoted(out,detail.model);
    literal(out, ",\"entry_id\":");
    decimal(out,u64(detail.second));
    literal(out, ",\"name\":");
    quoted(out,detail.name);
    literal(out, ",\"interface_ids\":");
    u64 interfaces = first + 2u64 + string_words(detail.name.count);
    words(out,input,interfaces,end - interfaces);
    literal(out, "}");
}

BindingKey id_key(Words input,u64 index) on cpu {
    return BindingKey(BindingBytes(word_location(input,index),4u64),BindingBytes(address(),0u64));
}

void reserve_binding(inout Observation state) on cpu {
    if (state.sets.count == state.set_capacity) {
        u64 capacity = state.set_capacity == 0u64 ? 8u64 : state.set_capacity * 2u64;
        handle heap = GetProcessHeap();
        if (state.sets.nodes == address()) {
            state.sets.nodes = HeapAlloc(heap,4,capacity * size_of<BindingNode>());
        } else {
            state.sets.nodes = HeapReAlloc(heap,4,state.sets.nodes,capacity * size_of<BindingNode>());
        }
        state.set_capacity = capacity;
    }
}

Text extension_set(BindingForest sets,Words input,u64 first_operand) on cpu {
    u64 found = find(sets,sets.names,id_key(input,first_operand));
    if (found == 0u64) { return Text(address(),0u64); }
    u64 name_word = node_at(sets,found).value;
    address name = word_location(input,name_word);
    // The grammar parser has checked the string terminator and UTF-8.
    u64 length = 0u64;
    while (unsafe_position<u8>(at(name,length)) != u8(0)) { length += 1u64; }
    return Text(name,length);
}

bool glsl(Text name) on cpu {
    array<u8,12> label = "GLSL.std.450";
    return bytes_compare(BindingBytes(name.bytes,name.count),BindingBytes(address_of(label[0]),12u64)) == 0;
}

void write_extension(Sink out,Words input,u64 first,Detail detail,BindingForest sets,Catalog catalog)
    on cpu requires nonzero(out.append) {
    Text set = extension_set(sets,input,first);
    Text name = Text(address(),0u64);
    if (glsl(set)) { name = extension_name(catalog,detail.second); }

    literal(out, ",\"extended_instruction\":{\"set_id\":");
    decimal(out,u64(detail.first));
    literal(out, ",\"set_name\":");
    optional_text(out,set);
    literal(out, ",\"number\":");
    decimal(out,u64(detail.second));
    literal(out, ",\"name\":");
    optional_text(out,name);
    literal(out, "}");
}

struct Utf8 { u64 index; u32 length; bool invalid; };

Utf8 utf8_status(Text text) on cpu {
    u64 index = 0u64;
    while (index < text.count) {
        u32 lead = u32(unsafe_position<u8>(at(text.bytes,index)));
        if (lead < 128) {
            index += 1u64;
            continue;
        }
        u32 count = 0;
        if (lead >= 194 && lead <= 223) { count = 2; }
        else if (lead >= 224 && lead <= 239) { count = 3; }
        else if (lead >= 240 && lead <= 244) { count = 4; }
        else { return Utf8(index,1,true); }
        u32 position = 1;
        while (position < count) {
            u64 next = index + u64(position);
            if (next == text.count) { return Utf8(index,0,true); }
            u32 byte = u32(unsafe_position<u8>(at(text.bytes,next)));
            u32 low = 128;
            u32 high = 191;
            if (position == 1) {
                if (lead == 224) { low = 160; }
                else if (lead == 237) { high = 159; }
                else if (lead == 240) { low = 144; }
                else if (lead == 244) { high = 143; }
            }
            if (byte < low || byte > high) { return Utf8(index,position,true); }
            position += 1;
        }
        index += u64(count);
    }
    return Utf8(index,0,false);
}

void write_mask(Sink out,Catalog catalog,Operand operand) on cpu requires nonzero(out.append) {
    append_text(out,operand.kind);
    literal(out,"(");
    u32 value = u32(operand.number);
    if (value == 0) {
        literal(out,"0x0");
    } else {
        NamedKind kind = named_kind(catalog,u32(operand.number >> 32));
        u64 index = 0u64;
        u32 remaining = value;
        while (index < kind.count && remaining != 0) {
            u64 row = (kind.symbols + index) * 2u64;
            u32 bits = catalog_word(catalog.symbols,row);
            if (bits != 0 && (remaining & bits) == bits) {
                if (remaining != value) { literal(out," | "); }
                Text name = catalog_text(catalog,catalog_word(catalog.symbols,row + 1u64));
                append_text(out,name);
                remaining &= ~bits;
            }
            index += 1u64;
        }
    }
    literal(out,")");
}

void instruction_position(Sink out,Fault fault) on cpu requires nonzero(out.append) {
    literal(out," for instruction #");
    decimal(out,fault.instruction);
    literal(out," at offset ");
    decimal(out,fault.byte_offset);
}

void format_fault(Sink out,Fault fault) on cpu requires nonzero(out.append) {
    FaultKind kind = fault.kind;
    if (kind == FaultKind::ShortHeader) {
        literal(out,"incomplete module header: expected more bytes in the stream at index ");
        decimal(out,fault.byte_offset);
    } else if (kind == FaultKind::BadMagic) {
        literal(out,"incorrect module header");
    } else if (kind == FaultKind::Endianness) {
        literal(out,"unsupported endianness");
    } else if (kind == FaultKind::Extent) {
        literal(out,"instruction extends past the original module");
    } else if (kind == FaultKind::ZeroWordCount) {
        literal(out,"zero word count found");
        instruction_position(out,fault);
    } else if (kind == FaultKind::UnknownOpcode) {
        literal(out,"unknown opcode (");
        decimal(out,u64(fault.value));
        literal(out,")");
        instruction_position(out,fault);
    } else if (kind == FaultKind::ExpectedOperand) {
        literal(out,"expected more operands");
        instruction_position(out,fault);
    } else if (kind == FaultKind::ExtraOperand) {
        literal(out,"found extra operands");
        instruction_position(out,fault);
    } else if (kind == FaultKind::UnsupportedType) {
        literal(out,"unsupported type");
        instruction_position(out,fault);
    } else if (kind == FaultKind::InvalidSpecOpcode) {
        literal(out,"incorrect SpecConstantOp number");
        instruction_position(out,fault);
    } else if (kind == FaultKind::WordLimit) {
        literal(out,"operand decoding error: reached word limit at index ");
        decimal(out,fault.byte_offset);
    } else if (kind == FaultKind::EndOfStream) {
        literal(out,"operand decoding error: expected more bytes in the stream at index ");
        decimal(out,fault.byte_offset);
    } else if (kind == FaultKind::InvalidSymbol) {
        literal(out,"operand decoding error: unknown value ");
        decimal(out,u64(fault.value));
        literal(out," for operand kind ");
        append_text(out,fault.detail);
        literal(out," at index ");
        decimal(out,fault.byte_offset);
    } else {
        literal(out,"operand decoding error: cannot decode string at index ");
        decimal(out,fault.byte_offset);
        if (fault.value == 0) {
            literal(out,": incomplete utf-8 byte sequence from index ");
        } else {
            literal(out,": invalid utf-8 sequence of ");
            decimal(out,u64(fault.value));
            literal(out," bytes from index ");
        }
        decimal(out,fault.utf8_index);
    }
}

enum Kind:u32 {
    ResultType=1; Result=2; Id=3; Scope=4; Memory=5; Bits=6; String=7; Extended=8;
    Spec=9; Context=10; SwitchPair=11; IdLiteralPair=12; IdPair=13;
    ExecutionModel=44;
};

struct Reader {
    Words input;
    Catalog catalog;
    u64 start;
    u64 end;
    u64 cursor;
    u64 ordinal;
    u64 emitted;
    Text name;
    Fault fault;
};

Fault problem(FaultKind kind,u64 start,u64 at,u64 ordinal) on cpu {
    return Fault(kind,0,start,at * 4u64,ordinal,Text(address(),0u64),0u64);
}

void fail(inout Reader reader,FaultKind kind,u64 at) on cpu {
    reader.fault = problem(kind,reader.start,at,reader.ordinal);
}

void emit(inout Reader reader,Sink out,u64 start,Operand operand) on cpu requires nonzero(out.append) {
    if (reader.emitted != 0u64) { literal(out,","); }
    write_operand(out,reader.input,start,reader.cursor - start,reader.catalog,operand);
    reader.emitted += 1u64;
}

void emit_simple<const N:u32>(inout Reader reader,Sink out,u64 start,read array<u8,N> kind,
    Text text,u64 number,OperandForm form) on cpu requires nonzero(out.append) {
    emit(reader,out,start,Operand(Text(address_of(kind[0]),u64(N)),text,number,form));
}

void emit_number<const N:u32>(inout Reader reader,Sink out,u64 start,read array<u8,N> kind,
    u64 value,OperandForm form) on cpu requires nonzero(out.append) {
    emit_simple(reader,out,start,kind,Text(address(),0u64),value,form);
}

Text terminated_text(Words input,u64 word_index,u64 end) on cpu {
    address bytes = word_location(input,word_index);
    u64 count = 0u64;
    u64 available = (end - word_index) * 4u64;
    while (count < available) {
        if (unsafe_position<u8>(at(bytes,count)) == u8(0)) { return Text(bytes,count); }
        count += 1u64;
    }
    return Text(address(),0u64);
}

void read_string(inout Reader reader,Sink out) on cpu requires nonzero(out.append) {
    u64 start = reader.cursor;
    Text text = terminated_text(reader.input,start,reader.end);
    if (text.bytes == address()) {
        fail(reader,FaultKind::WordLimit,reader.end);
        return;
    }
    Utf8 invalid = utf8_status(text);
    if (invalid.invalid) {
        fail(reader,FaultKind::InvalidString,start);
        reader.fault.value = invalid.length;
        reader.fault.utf8_index = invalid.index;
        return;
    }
    reader.cursor += string_words(text.count);
    reader.name = text;
    emit_simple(reader,out,start,"LiteralString",text,0u64,OperandForm::String);
}

bool take_word(inout Reader reader) on cpu {
    if (reader.cursor == reader.end) {
        fail(reader,FaultKind::WordLimit,reader.cursor);
        return false;
    }
    reader.cursor += 1u64;
    return true;
}

void read_atom(inout Reader reader,Sink out,u32 kind) on cpu requires nonzero(out.append) {
    if (kind == u32(Kind::String)) {
        read_string(reader,out);
        return;
    }
    u64 start = reader.cursor;
    if (!take_word(reader)) {
        if (kind >= 32) { fail(reader,FaultKind::EndOfStream,start); }
        return;
    }
    u32 value = word(reader.input,start);
    if (kind >= 32) {
        Catalog catalog = reader.catalog;
        NamedKind definition = named_kind(catalog,kind);
        if (definition.mask != 0 && (value & ~definition.mask) == 0) {
            u64 mask = (u64(kind) << 32) | u64(value);
            emit(reader,out,start,Operand(definition.name,Text(address(),0u64),mask,OperandForm::Mask));
            return;
        }
        Text name = Text(address(),0u64);
        if (definition.mask == 0) { name = enum_name(catalog,definition,value); }
        if (name.bytes == address()) {
            fail(reader,FaultKind::InvalidSymbol,start);
            reader.fault.value = value;
            reader.fault.detail = definition.name;
        } else {
            emit(reader,out,start,Operand(definition.name,name,0u64,OperandForm::Symbol));
        }
    } else if (kind == u32(Kind::Id)) {
        emit_number(reader,out,start,"IdRef",u64(value),OperandForm::Id);
    } else if (kind == u32(Kind::Scope)) {
        emit_number(reader,out,start,"IdScope",u64(value),OperandForm::Id);
    } else if (kind == u32(Kind::Memory)) {
        emit_number(reader,out,start,"IdMemorySemantics",u64(value),OperandForm::Id);
    } else if (kind == u32(Kind::Extended)) {
        emit_number(reader,out,start,"LiteralExtInstInteger",u64(value),OperandForm::ExtInteger);
    } else {
        emit_number(reader,out,start,"LiteralBit32",u64(value),OperandForm::Bits32);
    }
}

void read_parameters(inout Reader reader,Sink out,u32 kind,u32 value) on cpu requires nonzero(out.append) {
    Catalog catalog = reader.catalog;
    NamedKind definition = named_kind(catalog,kind);
    u64 index = 0u64;
    while (index < definition.selector_count) {
        u64 row = (definition.selectors + index) * 3u64;
        u32 mask = catalog_word(catalog.selectors,row);
        u32 selector = catalog_word(catalog.selectors,row + 1u64);
        if ((value & mask) == selector) {
            u32 span = catalog_word(catalog.selectors,row + 2u64);
            u64 first = u64(span >> 8);
            u64 count = u64(span & 255);
            u64 operand = 0u64;
            while (operand < count) {
                u32 argument = u32(unsafe_position<u8>(at(catalog.parameters,first + operand)));
                read_atom(reader,out,argument);
                if (reader.fault.kind != FaultKind::Success) { return; }
                operand += 1u64;
            }
        }
        index += 1u64;
    }
}

void read_operand(inout Reader reader,Sink out,u32 kind) on cpu requires nonzero(out.append) {
    if (kind == u32(Kind::IdLiteralPair) || kind == u32(Kind::IdPair)) {
        read_atom(reader,out,u32(Kind::Id));
        if (reader.fault.kind == FaultKind::Success) {
            u32 next = kind == u32(Kind::IdPair) ? u32(Kind::Id) : u32(Kind::Bits);
            read_atom(reader,out,next);
        }
        return;
    }
    u64 start = reader.cursor;
    read_atom(reader,out,kind);
    if (kind >= 32 && reader.fault.kind == FaultKind::Success) {
        read_parameters(reader,out,kind,word(reader.input,start));
    }
}

u64 numeric_type(BindingForest bindings,Words input,u64 type_word) on cpu {
    u64 node = find(bindings,bindings.imports,id_key(input,type_word));
    if (node == 0u64) { return 0u64; }
    return node_at(bindings,node).value;
}

void read_context_number(inout Reader reader,Sink out,u64 type_fact) on cpu requires nonzero(out.append) {
    u64 width = type_fact >> 2;
    if (width == 64u64) {
        u64 start = reader.cursor;
        if (!take_word(reader) || !take_word(reader)) { return; }
        u64 low = u64(word(reader.input,start));
        u64 high = u64(word(reader.input,start + 1u64));
        emit_number(reader,out,start,"LiteralBit64",low | (high << 32),OperandForm::Bits64);
    } else if (type_fact == 0u64 || width == 32u64 || width == 16u64 ||
        (width == 8u64 && (type_fact & 3u64) == 1u64)) {
        read_atom(reader,out,u32(Kind::Bits));
    } else {
        fail(reader,FaultKind::UnsupportedType,reader.cursor);
    }
}

void read_spec(inout Reader reader,Sink out) on cpu requires nonzero(out.append) {
    u64 start = reader.cursor;
    if (!take_word(reader)) { return; }
    u32 opcode = word(reader.input,start);
    Syntax syntax = syntax_for(reader.catalog,opcode);
    if (syntax.name.bytes == address()) {
        fail(reader,FaultKind::InvalidSpecOpcode,reader.cursor);
        return;
    }
    emit_number(reader,out,start,"LiteralSpecConstantOpInteger",u64(opcode),OperandForm::SpecOpcode);
    u64 index = 0u64;
    while (index < syntax.count) {
        Logical operand = logical_at(reader.catalog,syntax,index);
        u32 kind = operand.kind;
        if (kind == u32(Kind::Spec) || kind == u32(Kind::Context) || kind == u32(Kind::SwitchPair)) {
            fail(reader,FaultKind::InvalidSpecOpcode,reader.cursor);
            return;
        }
        if (kind != u32(Kind::ResultType) && kind != u32(Kind::Result)) {
            read_operand(reader,out,kind);
            if (reader.fault.kind != FaultKind::Success) { return; }
        }
        index += 1u64;
    }
}

void read_arguments(inout Reader reader,Sink out,BindingForest bindings,Syntax syntax,
    u64 first,u64 grammar_index) on cpu requires nonzero(out.append) {
    u64 index = grammar_index;
    while (index < syntax.count) {
        Logical operand = logical_at(reader.catalog,syntax,index);
        if (reader.cursor == reader.end) {
            if (operand.quantifier == 0) { fail(reader,FaultKind::ExpectedOperand,reader.cursor); }
            return;
        }
        u32 kind = operand.kind;
        if (kind == u32(Kind::Context)) {
            read_context_number(reader,out,numeric_type(bindings,reader.input,reader.start + 1u64));
        } else if (kind == u32(Kind::SwitchPair)) {
            read_context_number(reader,out,numeric_type(bindings,reader.input,first));
            if (reader.fault.kind == FaultKind::Success) { read_atom(reader,out,u32(Kind::Id)); }
        } else if (kind == u32(Kind::Spec)) {
            read_spec(reader,out);
        } else {
            read_operand(reader,out,kind);
        }
        if (reader.fault.kind != FaultKind::Success) { return; }
        if (operand.quantifier != 2) { index += 1u64; }
    }
    if (reader.cursor != reader.end) { fail(reader,FaultKind::ExtraOperand,reader.cursor); }
}

void remember_type(inout Observation state,Words input,u32 opcode,Syntax syntax,Instruction inst,
    u64 start,u64 first) on cpu {
    if (inst.has_result == 0) { return; }
    u64 value = 0u64;
    if (opcode == 21 || opcode == 22) {
        value = (u64(word(input,first)) << 2) | (opcode == 21 ? 1u64 : 2u64);
    } else if (!syntax.type_definition && inst.has_type != 0) {
        value = numeric_type(state.sets,input,start + 1u64);
    }
    if (value != 0u64) {
        reserve_binding(state);
        u64 result_word = start + 1u64 + u64(inst.has_type);
        BindingInsert result = insert_binding(state.sets,state.sets.imports,id_key(input,result_word),value,true);
        state.sets.imports = result.root;
    }
}

void annotate(inout Observation state,Reader reader,Host host,Sink out,u32 opcode,u64 first) on cpu
    requires nonzero(host.append) requires nonzero(out.append) {
    if (opcode == 11) {
        reserve_binding(state);
        BindingInsert result = insert_binding(state.sets,state.sets.names,id_key(reader.input,first - 1u64),first,true);
        state.sets.names = result.root;
    } else if (opcode == 15) {
        u32 model = word(reader.input,first);
        Catalog catalog = reader.catalog;
        Text model_name = enum_name(catalog,named_kind(catalog,u32(Kind::ExecutionModel)),model);
        Detail detail = Detail(reader.name,model_name,model,word(reader.input,first + 1u64));
        write_entry(Sink(host.summary,host.append),reader.input,reader.start,first,reader.end,detail,state.entry_count);
        state.entry_count += 1u64;
    } else if (opcode == 12) {
        Text empty = Text(address(),0u64);
        Detail detail = Detail(empty,empty,word(reader.input,first),word(reader.input,first + 1u64));
        write_extension(out,reader.input,first,detail,state.sets,reader.catalog);
    }
}

Fault read_instruction(inout Observation state,Words input,Host host,Catalog catalog,u64 start,u64 ordinal)
    on cpu requires nonzero(host.append) {
    u32 header = word(input,start);
    u64 length = u64(header >> 16);
    if (length == 0u64) { return problem(FaultKind::ZeroWordCount,start,start,ordinal); }
    if (length > input.count - start) { return problem(FaultKind::Extent,start,start,ordinal); }
    u32 opcode = header & 65535;
    Syntax syntax = syntax_for(catalog,opcode);
    if (syntax.name.bytes == address()) {
        Fault fault = problem(FaultKind::UnknownOpcode,start,start,ordinal);
        fault.value = opcode;
        return fault;
    }

    u64 end = start + length;
    u64 first = start + 1u64;
    u64 index = 0u64;
    Instruction inst = Instruction(syntax.name,0,0,0,0);
    while (index < syntax.count) {
        Logical operand = logical_at(catalog,syntax,index);
        if (operand.kind != u32(Kind::ResultType) && operand.kind != u32(Kind::Result)) { break; }
        if (first == end) { return problem(FaultKind::ExpectedOperand,start,first,ordinal); }
        if (operand.kind == u32(Kind::ResultType)) {
            inst.has_type = 1;
            inst.type_id = word(input,first);
        } else {
            inst.has_result = 1;
            inst.result_id = word(input,first);
        }
        first += 1u64;
        index += 1u64;
    }

    Sink out = Sink(host.instructions,host.append);
    write_operation(out,input,start,length,inst);
    Reader reader = Reader(input,catalog,start,end,first,ordinal,0u64,Text(address(),0u64),
        problem(FaultKind::Success,start,start,ordinal));
    read_arguments(reader,out,state.sets,syntax,first,index);
    if (reader.fault.kind != FaultKind::Success) { return reader.fault; }
    literal(out,"]");
    remember_type(state,input,opcode,syntax,inst,start,first);
    annotate(state,reader,host,out,opcode,first);
    literal(out,"}");
    state.cursor = end;
    return reader.fault;
}

Fault read_with_catalog(Words input,Host host,Catalog catalog) on cpu requires nonzero(host.append) {
    if (input.count < HEADER_WORDS) {
        return problem(FaultKind::ShortHeader,0xffffffffffffffffu64,input.count,0u64);
    }
    u32 magic = word(input,0u64);
    if (magic == 0x03022307) { return problem(FaultKind::Endianness,0u64,0u64,0u64); }
    if (magic != SPIRV_MAGIC) { return problem(FaultKind::BadMagic,0u64,0u64,0u64); }

    begin(input,Sink(host.summary,host.append));
    BindingForest sets = BindingForest(address(),0u64,0u64,0u64);
    Observation state = Observation(HEADER_WORDS,0u64,sets,0u64);
    u64 ordinal = 1u64;
    Fault fault = problem(FaultKind::Success,0u64,0u64,0u64);
    while (state.cursor < input.count) {
        fault = read_instruction(state,input,host,catalog,state.cursor,ordinal);
        if (fault.kind != FaultKind::Success) { break; }
        ordinal += 1u64;
    }
    if (state.sets.nodes != address()) { HeapFree(GetProcessHeap(),0,state.sets.nodes); }
    return fault;
}

extern "C" ReadOutcome read_module(Words input,Host host) on cpu requires nonzero(host.append) {
    handle heap = GetProcessHeap();
    address base = HeapAlloc(heap,0,SPIRV_DATA_BYTES);
    if (base == address()) {
        literal(Sink(host.diagnostic,host.append),"cannot allocate SPIR-V catalog storage");
        return ReadOutcome(0xffffffffffffffffu64,false);
    }
    unpack_catalog(base);
    Catalog catalog = Catalog(at(base,SPIRV_NAMES_OFFSET),at(base,SPIRV_OPCODES_OFFSET),
        at(base,SPIRV_LOGICAL_OFFSET),at(base,SPIRV_NAMED_KINDS_OFFSET),
        at(base,SPIRV_SYMBOLS_OFFSET),at(base,SPIRV_SELECTORS_OFFSET),
        at(base,SPIRV_PARAMETERS_OFFSET),at(base,SPIRV_GLSL_OFFSET));
    Fault fault = read_with_catalog(input,host,catalog);
    bool valid = fault.kind == FaultKind::Success;
    if (!valid) { format_fault(Sink(host.diagnostic,host.append),fault); }
    HeapFree(heap,0,base);
    return ReadOutcome(fault.word_offset,valid);
}

extern "C" BytesOutcome read_bytes(address data,u64 length,Host host) on cpu requires nonzero(host.append) {
    u64 words = length / 4u64;
    if (length % 4u64 != 0u64) {
        Sink out = Sink(host.diagnostic,host.append);
        literal(out,"SPIR-V file ends with an incomplete word at byte ");
        decimal(out,words * 4u64);
        return BytesOutcome(ReadOutcome(0u64,false),true);
    }
    return BytesOutcome(read_module(Words(data,words),host),false);
}

extern "C" void finish(address output,Text instructions,cfn<void,address,address,u64> append)
    on cpu requires nonzero(append) {
    Sink out = Sink(output,append);
    literal(out, "],\"instructions\":[");
    append_text(out,instructions);
    literal(out, "]}");
}

const u64 NO_POSITION = 0xffffffffffffffffu64;

struct ImageLocation { u64 stage; Text field; u64 index; bool shader; };

void image_location(Sink diagnostic,ImageLocation location) on cpu requires nonzero(diagnostic.append) {
    if (location.stage != NO_POSITION) {
        literal(diagnostic,"stage[");
        decimal(diagnostic,location.stage);
        literal(diagnostic,"]: ");
    }
    append_text(diagnostic,location.field);
    if (location.index != NO_POSITION) {
        literal(diagnostic,"[");
        decimal(diagnostic,location.index);
        literal(diagnostic,"]");
    }
    literal(diagnostic,": ");
    if (location.shader) { literal(diagnostic,"words: "); }
}

ReadOutcome image_module(Words words,Sink destination,ImageOutput output,ImageLocation location)
    on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    Host unit = Host(destination.output,output.host.instructions,output.host.diagnostic,output.host.append);
    output.clear(unit.instructions);
    output.clear(unit.diagnostic);
    image_location(Sink(unit.diagnostic,unit.append),location);
    ReadOutcome outcome = read_module(words,unit);
    if (outcome.valid) { finish(unit.summary,output.view(unit.instructions),unit.append); }
    return outcome;
}

ReadOutcome image_field<const N:u32>(Words words,Sink destination,ImageOutput output,u64 stage,
    read array<u8,N> field) on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (words.data == address()) {
        literal(destination,"null");
        return ReadOutcome(0u64,true);
    }
    ImageLocation location = ImageLocation(stage,Text(address_of(field[0]),u64(N)),NO_POSITION,false);
    return image_module(words,destination,output,location);
}

ReadOutcome image_shader(ShaderView shader,Sink destination,ImageOutput output,ImageLocation location)
    on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    literal(destination,"{\"kind\":\"spirv_shader\",\"ranks\":");
    if (shader.ranks != 0u64) { literal(destination,"true"); }
    else { literal(destination,"false"); }
    literal(destination,",\"module\":");
    ReadOutcome outcome = image_module(shader.words,destination,output,location);
    if (outcome.valid) { literal(destination,"}"); }
    return outcome;
}

ReadOutcome shader_field<const N:u32>(ShaderView shader,Sink destination,ImageOutput output,u64 stage,
    read array<u8,N> field,u64 index) on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (shader.words.data == address()) {
        literal(destination,"null");
        return ReadOutcome(0u64,true);
    }
    ImageLocation location = ImageLocation(stage,Text(address_of(field[0]),u64(N)),index,true);
    return image_shader(shader,destination,output,location);
}

ReadOutcome terminal_field<const N:u32>(TerminalEntry terminal,address additional,ImageSource source,
    Sink destination,ImageOutput output,u64 stage,
    read array<u8,N> field) on cpu requires nonzero(destination.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) requires nonzero(source.shader) {
    if (terminal.kind == TerminalKind::Canonical) {
        literal(destination,"{\"canonical\":true}");
        return ReadOutcome(0u64,true);
    }
    if (terminal.kind == TerminalKind::Alternate) {
        return shader_field(source.shader(additional,terminal.index),destination,output,stage,field,NO_POSITION);
    }
    literal(destination,"null");
    return ReadOutcome(0u64,true);
}

ReadOutcome image_finish(StageView stage,Sink early,ImageOutput output,u64 index) on cpu
    requires nonzero(early.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (stage.finish_name.bytes == address()) {
        literal(early,"null");
        return ReadOutcome(0u64,true);
    }
    literal(early,"{\"name\":");
    quoted(early,stage.finish_name);
    literal(early,",\"module\":");
    ReadOutcome outcome = image_field(stage.finish_words,early,output,index,"finish");
    if (outcome.valid) { literal(early,"}"); }
    return outcome;
}

ReadOutcome image_sort(address additional,u64 count,ImageSource source,Sink early,ImageOutput output,u64 stage)
    on cpu requires nonzero(source.shader) requires nonzero(early.append) requires nonzero(output.host.append)
    requires nonzero(output.clear) requires nonzero(output.view) {
    if (count == 0u64) {
        literal(early,"null");
        return ReadOutcome(0u64,true);
    }
    literal(early,"[");
    u64 index = 0u64;
    while (index < count) {
        if (index != 0u64) { literal(early,","); }
        ReadOutcome outcome = shader_field(source.shader(additional,index),early,output,stage,"sort",index);
        if (!outcome.valid) { return outcome; }
        index += 1u64;
    }
    literal(early,"]");
    return ReadOutcome(0u64,true);
}

Words report_words(ShaderWords words) on cpu {
    return Words(words.data,words.count);
}

AdditionalEntries select_entries(StageShaders inputs,address additional,ImageSource source) on cpu
    requires nonzero(source.words) {
    if (inputs.shape.width != 0) {
        return additional_entries(inputs,additional,source.words);
    }
    // A StageShaders record is produced by the same scan plan as the GPU loader.
    abort();
    let absent = TerminalEntry(0u64,TerminalKind::Absent);
    return AdditionalEntries(0u64,inputs.additional_count,absent,absent);
}

ReadOutcome image_stage(ImageSource source,ImageOutput output,u64 index) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.clear) requires nonzero(output.view) {
    StageView stage = source.stage(source.context,index);
    Sink early = Sink(output.early,output.host.append);
    output.clear(early.output);

    // These three fields are decoded first, but occur later in the public record.
    ReadOutcome outcome = image_finish(stage,early,output,index);
    if (!outcome.valid) { return outcome; }
    u64 finish_end = output.view(early.output).count;
    let inputs = stage.shaders;
    let entries = select_entries(inputs,stage.additional,source);
    outcome = image_sort(stage.additional,entries.sort,source,early,output,index);
    if (!outcome.valid) { return outcome; }
    u64 sort_end = output.view(early.output).count;
    if (entries.single_group < inputs.additional_count) {
        outcome = shader_field(source.shader(stage.additional,entries.single_group),early,output,index,
            "single_group",NO_POSITION);
        if (!outcome.valid) { return outcome; }
    } else {
        literal(early,"null");
    }

    Sink out = Sink(output.host.summary,output.host.append);
    Text pending = output.view(early.output);
    literal(out,"{\"kind\":\"spirv_stage\",\"main\":");
    outcome = image_field(report_words(stage.shaders.main),out,output,index,"main");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"tail\":");
    outcome = image_field(report_words(stage.shaders.tail),out,output,index,"tail");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"scan_add\":");
    outcome = image_field(stage.scan_add,out,output,index,"scan_add");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"finish\":");
    append_text(out,Text(pending.bytes,finish_end));
    literal(out,",\"dispatch\":");
    outcome = image_field(stage.dispatch,out,output,index,"dispatch");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"selector\":");
    outcome = image_field(report_words(stage.shaders.selector),out,output,index,"selector");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"sort\":");
    append_text(out,Text(at(pending.bytes,finish_end),sort_end - finish_end));
    literal(out,",\"single_group\":");
    append_text(out,Text(at(pending.bytes,sort_end),pending.count - sort_end));
    literal(out,",\"terminal_root\":");
    outcome = terminal_field(entries.root,stage.additional,source,out,output,index,"terminal_root");
    if (!outcome.valid) { return outcome; }
    literal(out,",\"terminal_tail\":");
    outcome = terminal_field(entries.tail,stage.additional,source,out,output,index,"terminal_tail");
    if (outcome.valid) { literal(out,"}"); }
    return outcome;
}

extern "C" ReadOutcome write_shader(ShaderView shader,ImageOutput output) on cpu
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear) {
    array<u8,5> field = "words";
    ImageLocation location = ImageLocation(NO_POSITION,Text(address_of(field[0]),5u64),NO_POSITION,false);
    return image_shader(shader,Sink(output.host.summary,output.host.append),output,location);
}

extern "C" ReadOutcome write_image(Text name,u64 stages,u64 plan,ImageSource source,ImageOutput output) on cpu
    requires nonzero(source.stage) requires nonzero(source.words) requires nonzero(source.shader)
    requires nonzero(output.host.append) requires nonzero(output.view) requires nonzero(output.clear) {
    Sink out = Sink(output.host.summary,output.host.append);
    literal(out,"{\"kind\":\"gpu_program_image\",\"program\":");
    quoted(out,name);
    literal(out,",\"offset_basis\":\"each_module_relative\",\"stages\":[");
    u64 index = 0u64;
    while (index < min(stages,plan)) {
        if (index != 0u64) { literal(out,","); }
        ReadOutcome outcome = image_stage(source,output,index);
        if (!outcome.valid) { return outcome; }
        index += 1u64;
    }
    literal(out,"]}");
    return ReadOutcome(0u64,true);
}
