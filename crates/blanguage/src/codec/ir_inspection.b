module codec.ir_inspection;

// Labels follow the report shapes and field order consumed by the SDK.
const array<u8,2791> LABEL_TEXT = "prefix_countbindingwordselectionregionoffsetbytesprefix_relationdomaindomain_regioncountelement_rangescalarintervalsknown_bitselement_indextargetlocalbaselendataconstantvaluewordsindexviewaddressstridepointeraliasestilereferencestorageexternallibrarysymboldefinednameindirectregistertypeorigininput_registersaccesssource_parameterinstancesitegenerated_parameterimplicit_frameimplicit_frame_argumentparameter_argumentvaluesmemory_accessaliastextureelementparameterStoreAddSubExchangeMinMaxAndOrXorLoadCompareExchangeexpecteddesiredfailureAnyClosestregistersFAddFSubFMulFDivIAddISubIMulShiftLeftShiftRightLogicalShiftRightArithmeticComparepredicateQuotientdstRemainderBothquotientremainderbitsTextureSampleresultcoordinatelodsource_sitegenerated_originTextureSizelevelTextureBindingAddressTextureLevelsTextureAddressTextureFormatTextureReadTextureFetchLoadIndexedsourceStoreIndexedAtomicoperationorderAppendacceptedTileBarrierTilePublishTileCollectiveoperatorresultsTileLengthTileLaneTileLoadSubgroupargumentPrintCallargumentsmemorymemory_useerrorViewLoadRayQueryscenedirectionminimummaximumcull_back_facesConstantFunctionAddressPositionAddressBufferStrideIndexUniformLoadLocalslotStoreLocalLoadLocalIndexedStoreLocalIndexedUnaryaBinarybIntegerDividesrcdivisorCastMathargsSelectconditionIfyesnoLooptestbodyBreakContinueScopeExitRaiseCleanupcomponentend_componentvalue_irentry_originlocalsinputsoutputscodefunction_irfalliblesource_originparametersreductionsource_wordtarget_wordreduction_specfieldscustom_reductionsource_typeprojectidentitycombineMapReduceCustomReduceCustomScanhead_wordCustomSegmentedReduceSegmentedReduceScanExclusiveCompactflagsflag_wordcount_wordStableSortkeyskeywidthinputpublishedstage_irprefixboundary_beforeoperation_sourcereadswritescross_accessprefix_guaranteeselement_guaranteestilesreduction_kernel_irstageinvariant_endinitialize_endproject_endinvariantsprojectedinitialleftrighttexture_bindingdimensionformatsame_lengthprogram_irinterfacesource_stagesaccelerationstexturesprefix_requirementselement_requirementslength_requirementsstagesresourcestypesprogramsresource_programprogramapplication_irfunctionsimportsmodule_irexportsF32U32I32BoolU64I64F64U8I8U16I16ValueReadWriteInOutAtomicRelaxedAcquireReleaseAcquireReleaseEqualNotEqualLessGreaterLessEqualGreaterEqualReduceSumScanExclusiveSumReduceMinReduceMaxScanExclusiveMinScanExclusiveMaxReduceBitAndReduceBitOrReduceBitXorScanExclusiveBitAndScanExclusiveBitOrScanExclusiveBitXorLaneSizeIdElectAnyAllCountPrefixCountBroadcastFirstShuffleShuffleXorShuffleUpShuffleDownSumExclusiveSumMinMaxBitAndBitOrBitXorExclusiveBitAndExclusiveBitOrExclusiveBitXorFloatNegateSignedNegateUnsignedNegateLogicalNotBitNotBitcastAbsFloorSinCosPowExpLogExp2Log2SqrtMinMaxCeilSumMinMaxBitAndBitOrBitXorAscendingDescendingComputeCpuGpu";

const array<u32,349> LABEL_OFFSETS = array<u32,349>(
    0, 0, 12, 19, 23, 32, 38, 44, 49, 64, 70, 83, 88, 101, 107, 116,
    126, 139, 145, 150, 154, 157, 161, 169, 174, 179, 184, 188, 195, 201, 208, 215,
    219, 228, 235, 243, 250, 256, 263, 267, 275, 283, 287, 293, 308, 314, 330, 338,
    342, 361, 375, 398, 416, 422, 435, 440, 447, 454, 463, 468, 471, 474, 482, 485,
    488, 491, 493, 496, 500, 515, 523, 530, 537, 540, 547, 556, 560, 564, 568, 572,
    576, 580, 584, 593, 610, 630, 637, 646, 654, 657, 666, 670, 678, 687, 691, 704,
    710, 720, 723, 734, 750, 761, 766, 787, 800, 814, 827, 838, 850, 861, 867, 879,
    885, 894, 899, 905, 913, 924, 935, 949, 957, 964, 974, 982, 990, 998, 1006, 1011,
    1015, 1024, 1030, 1040, 1045, 1053, 1061, 1066, 1075, 1082, 1089, 1104, 1112, 1127, 1142, 1154,
    1159, 1166, 1175, 1179, 1189, 1205, 1222, 1227, 1228, 1234, 1235, 1248, 1251, 1258, 1262, 1266,
    1270, 1276, 1285, 1287, 1290, 1292, 1296, 1300, 1304, 1309, 1317, 1322, 1326, 1331, 1338, 1347,
    1360, 1368, 1380, 1386, 1392, 1399, 1403, 1414, 1422, 1435, 1445, 1454, 1465, 1476, 1490, 1496,
    1512, 1523, 1530, 1538, 1545, 1548, 1554, 1566, 1576, 1585, 1606, 1621, 1634, 1641, 1646, 1655,
    1665, 1675, 1679, 1682, 1687, 1692, 1701, 1709, 1715, 1730, 1746, 1751, 1757, 1769, 1786, 1804,
    1809, 1828, 1833, 1846, 1860, 1871, 1881, 1890, 1897, 1901, 1906, 1921, 1930, 1936, 1947, 1957,
    1966, 1979, 1992, 2000, 2019, 2039, 2058, 2064, 2073, 2078, 2086, 2102, 2109, 2123, 2132, 2139,
    2148, 2155, 2158, 2161, 2164, 2168, 2171, 2174, 2177, 2179, 2181, 2184, 2187, 2192, 2196, 2201,
    2206, 2212, 2219, 2226, 2233, 2247, 2252, 2260, 2264, 2271, 2280, 2292, 2301, 2317, 2326, 2335,
    2351, 2367, 2379, 2390, 2402, 2421, 2439, 2458, 2462, 2466, 2468, 2473, 2476, 2479, 2484, 2495,
    2509, 2516, 2526, 2535, 2546, 2549, 2561, 2564, 2567, 2573, 2578, 2584, 2599, 2613, 2628, 2639,
    2651, 2665, 2675, 2681, 2688, 2691, 2696, 2699, 2702, 2705, 2708, 2711, 2715, 2719, 2723, 2726,
    2729, 2733, 2736, 2739, 2742, 2748, 2753, 2759, 2768, 2778, 2785, 2788, 2791
);

const array<u32,141> SHAPE_OFFSETS = array<u32,141>(
    0, 3, 6, 9, 13, 19, 23, 26, 29, 31, 33, 35, 38, 42, 47, 50,
    54, 57, 59, 61, 65, 70, 75, 80, 81, 82, 86, 90, 95, 98, 102, 104,
    106, 108, 110, 112, 114, 116, 118, 120, 121, 125, 127, 129, 130, 131, 132, 133,
    134, 135, 136, 137, 138, 139, 140, 141, 142, 144, 146, 148, 151, 153, 155, 162,
    168, 173, 178, 183, 188, 196, 203, 210, 217, 227, 234, 237, 242, 248, 252, 256,
    263, 270, 275, 285, 293, 303, 309, 314, 319, 324, 328, 333, 338, 343, 351, 359,
    366, 373, 379, 386, 392, 397, 403, 410, 416, 422, 425, 428, 432, 435, 439, 444,
    447, 450, 458, 465, 470, 474, 481, 482, 484, 486, 489, 493, 497, 502, 509, 513,
    517, 521, 524, 525, 542, 554, 559, 562, 575, 578, 581, 587, 593
);

const array<u32,593> SHAPE_LABELS = array<u32,593>(
    1, 2, 3, 4, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 2, 6,
    13, 14, 15, 16, 2, 6, 17, 0, 0, 0, 18, 19, 20, 21, 2, 22,
    7, 23, 24, 21, 2, 25, 26, 27, 25, 28, 29, 27, 25, 28, 30, 31,
    31, 25, 32, 33, 6, 3, 34, 35, 36, 37, 38, 39, 40, 23, 41, 42,
    43, 32, 41, 44, 42, 43, 45, 25, 38, 46, 47, 48, 25, 38, 46, 47,
    49, 50, 51, 25, 38, 47, 23, 41, 52, 42, 32, 41, 44, 27, 42, 53,
    54, 44, 55, 2, 56, 57, 58, 23, 59, 23, 60, 23, 61, 23, 62, 23,
    63, 23, 64, 23, 65, 23, 66, 23, 67, 68, 69, 70, 71, 72, 40, 73,
    74, 75, 76, 77, 78, 79, 80, 81, 64, 65, 66, 82, 83, 84, 85, 86,
    87, 88, 89, 88, 90, 91, 92, 22, 93, 40, 40, 94, 95, 55, 96, 97,
    98, 99, 100, 95, 55, 101, 98, 99, 102, 88, 55, 98, 99, 103, 88, 55,
    98, 99, 104, 88, 55, 98, 99, 105, 88, 55, 98, 99, 106, 88, 55, 96,
    101, 7, 98, 99, 107, 95, 55, 96, 101, 98, 99, 108, 88, 109, 6, 3,
    98, 99, 110, 109, 6, 3, 23, 98, 99, 111, 95, 13, 17, 3, 6, 112,
    113, 98, 99, 114, 115, 17, 11, 52, 98, 99, 116, 98, 99, 117, 31, 52,
    98, 99, 118, 119, 31, 120, 98, 99, 121, 88, 98, 99, 122, 88, 98, 99,
    123, 88, 31, 25, 3, 98, 99, 124, 88, 119, 23, 125, 98, 99, 126, 88,
    23, 98, 99, 127, 17, 128, 129, 130, 95, 52, 131, 98, 99, 132, 88, 27,
    25, 28, 3, 98, 99, 133, 134, 42, 135, 136, 137, 138, 95, 98, 99, 139,
    88, 13, 93, 98, 99, 140, 88, 17, 98, 99, 141, 88, 27, 98, 99, 142,
    88, 2, 98, 99, 143, 88, 98, 99, 144, 88, 6, 98, 99, 145, 88, 146,
    98, 99, 147, 146, 23, 98, 99, 148, 88, 19, 20, 25, 3, 98, 99, 149,
    19, 20, 25, 3, 23, 98, 99, 67, 88, 2, 25, 3, 98, 99, 58, 2,
    25, 3, 23, 98, 99, 150, 88, 119, 151, 98, 99, 152, 88, 119, 151, 153,
    98, 99, 154, 95, 155, 156, 98, 99, 157, 88, 155, 98, 99, 158, 88, 119,
    159, 98, 99, 160, 88, 161, 151, 153, 98, 99, 162, 161, 163, 164, 98, 99,
    165, 161, 166, 167, 98, 99, 168, 98, 99, 169, 98, 99, 170, 167, 98, 99,
    171, 98, 99, 172, 131, 98, 99, 173, 146, 167, 98, 99, 174, 3, 40, 18,
    175, 41, 176, 177, 99, 74, 178, 179, 180, 181, 182, 38, 183, 184, 185, 95,
    167, 186, 109, 187, 17, 188, 189, 190, 41, 119, 191, 190, 192, 41, 193, 194,
    195, 196, 197, 52, 198, 52, 199, 52, 200, 201, 52, 200, 11, 202, 52, 200,
    11, 203, 52, 41, 119, 200, 204, 109, 205, 206, 17, 11, 207, 208, 109, 17,
    209, 210, 3, 13, 113, 31, 109, 41, 211, 212, 2, 3, 213, 214, 9, 215,
    4, 112, 216, 217, 99, 74, 178, 181, 218, 219, 220, 221, 222, 223, 224, 225,
    226, 227, 228, 229, 109, 230, 231, 232, 233, 95, 234, 38, 235, 11, 236, 237,
    232, 233, 238, 239, 240, 184, 99, 241, 242, 243, 221, 244, 222, 245, 246, 247,
    248, 249, 250, 17, 251, 252, 38, 167, 253, 254, 247, 255, 38, 253, 254, 256,
    247
);

const array<u32,11> ENUM_LABELS = array<u32,11>(
    257, 268, 273, 277, 283, 295, 318, 324, 337, 343, 345
);

address at(address bytes,u64 offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}
u32 word_at(address base,u64 index) on cpu {
    return unsafe_position<u32>(at(base,index*4u64));
}

void write_label(IrHost host,address out,u32 id) on cpu requires nonzero(host.string) {
    let offsets=address_of(LABEL_OFFSETS[0]);
    let start=u64(word_at(offsets,u64(id)));
    let end=u64(word_at(offsets,u64(id)+1u64));
    host.string(out,IrText(at(address_of(LABEL_TEXT[0]),start),end-start));
}

void literal<const N:u32>(IrHost host,address out,read array<u8,N> text) on cpu
    requires nonzero(host.text) {
    host.text(out,IrText(address_of(text[0]),u64(N)));
}

void hex_word(IrHost host,address out,u64 word) on cpu requires nonzero(host.text) {
    array<u8,18> text="0x0000000000000000";
    let data=address_of(text[0]);
    u64 index=18u64;
    while(index>2u64){
        index-=1u64;
        let nibble=(word>>((17u64-index)*4u64))&15u64;
        unsafe_position<u8>(at(data,index))=u8(nibble<10u64 ? 48u64+nibble : 87u64+nibble);
    }
    literal(host,out,"\"");
    host.text(out,IrText(data,18u64));
    literal(host,out,"\"");
}

void write_fields(IrFields fields,address out,IrHost host) on cpu requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number) {
    let shapes=address_of(SHAPE_OFFSETS[0]);
    let keys=address_of(SHAPE_LABELS[0]);
    let start=u64(word_at(shapes,u64(fields.shape)));
    let kind=word_at(keys,start);
    let values=address_of(fields.values[0]);
    let count=u64(word_at(shapes,u64(fields.shape)+1u64))-start-1u64;
    if(kind==0){
        literal(host,out,"[");
    }else{
        literal(host,out,"{\"kind\":");
        write_label(host,out,kind);
    }
    u64 index=0u64;
    while(index<count){
        let value=unsafe_position<IrValue>(at(values,index*size_of<IrValue>()));
        if(value.kind!=ValueKind::Missing){
            if(kind!=0||index!=0u64){literal(host,out,",");}
            if(kind!=0){
                write_label(host,out,word_at(keys,start+index+1u64));
                literal(host,out,":");
            }
            write_value(value,out,host);
        }
        index+=1u64;
    }
    if(kind==0){literal(host,out,"]");}else{literal(host,out,"}");}
}

extern "C" void write_report_item(IrValue value,u64 ordinal,address out,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number) {
    if(ordinal!=0u64){literal(host,out,",");}
    write_value(value,out,host);
}

void write_value(IrValue value,address out,IrHost host) on cpu requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number) {
    if(value.kind==ValueKind::Null){literal(host,out,"null");return;}
    if(value.kind==ValueKind::Boolean){
        if(value.word==0u64){literal(host,out,"false");}else{literal(host,out,"true");}
        return;
    }
    if(value.kind==ValueKind::Number){host.number(out,value.word);return;}
    if(value.kind==ValueKind::Hex){hex_word(host,out,value.word);return;}
    if(value.kind==ValueKind::Text){host.string(out,IrText(value.data,value.word));return;}
    if(value.kind==ValueKind::Label){
        let start=word_at(address_of(ENUM_LABELS[0]),u64(value.role));
        write_label(host,out,start+u32(value.word));
        return;
    }
    if(value.kind==ValueKind::List){
        literal(host,out,"[");
        host.visit(value,out,IrText(address(),0u64),0);
        literal(host,out,"]");
        return;
    }
    if(value.kind==ValueKind::Raw){host.raw(value,out);return;}
    write_fields(host.project(value),out,host);
}

bool equal(IrText first,IrText second) on cpu {
    if(first.bytes!=second.bytes){return false;}
    u64 index=0u64;
    while(index<first.bytes){
        if(unsafe_position<u8>(at(first.data,index))!=unsafe_position<u8>(at(second.data,index))){return false;}
        index+=1u64;
    }
    return true;
}

extern "C" u32 write_named_item(IrValue value,IrText name,address out,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number) {
    let fields=host.project(value);
    let actual=fields.values[0];
    if(!equal(IrText(actual.data,actual.word),name)){return 1;}
    write_fields(fields,out,host);
    return 0;
}

extern "C" void write_report(IrValue value,address out,IrHost host) on cpu requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number) {
    write_value(value,out,host);
}
extern "C" u32 write_named_report(IrValue functions,IrText name,address out,IrHost host) on cpu requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number) {
    return host.visit(functions,out,name,1)==0 ? 1 : 0;
}
