module bootstrap.spirv_observation_catalog;
import bootstrap.spirv_catalog;

address at(address bytes, u64 offset) on cpu {
    return unsafe_address(address_bits(bytes) + offset);
}

address word_location(Words input, u64 index) on cpu {
    return at(input.data, index * 4u64);
}

u32 word(Words input, u64 index) on cpu {
    return unsafe_position<u32>(word_location(input, index));
}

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

u64 spirv_catalog_bytes() on cpu {
    return SPIRV_DATA_BYTES;
}

Catalog init_spirv_catalog(address base) on cpu {
    unpack_catalog(base);
    return Catalog(at(base, SPIRV_NAMES_OFFSET), at(base, SPIRV_OPCODES_OFFSET),
        at(base, SPIRV_LOGICAL_OFFSET), at(base, SPIRV_NAMED_KINDS_OFFSET),
        at(base, SPIRV_SYMBOLS_OFFSET), at(base, SPIRV_SELECTORS_OFFSET),
        at(base, SPIRV_PARAMETERS_OFFSET), at(base, SPIRV_GLSL_OFFSET));
}
