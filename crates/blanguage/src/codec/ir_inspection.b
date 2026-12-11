module codec.ir_inspection;
import blink.text_core;

// Labels follow the report shapes and field order consumed by the SDK.
const array<u8,6604> LABEL_TEXT="prefix_countbindingwordselectionregionoffsetbytesprefix_relationdomaindomain_regioncountelement_rangescalarintervalsknown_bitselement_indextargetlocalbaselendataconstantvaluewordsindexviewaddressstridepointeraliasestilereferencestorageexternallibrarysymboldefinednameindirectregistertypeorigininput_registersaccesssource_parameterinstancesitegenerated_parameterimplicit_frameimplicit_frame_argumentparameter_argumentvaluesmemory_accessaliastextureelementparameterStoreAddSubExchangeMinMaxAndOrXorLoadCompareExchangeexpecteddesiredfailureAnyClosestregistersFAddFSubFMulFDivIAddISubIMulShiftLeftShiftRightLogicalShiftRightArithmeticComparepredicateQuotientdstRemainderBothquotientremainderbitsTextureSampleresultcoordinatelodsource_sitegenerated_originTextureSizelevelTextureBindingAddressTextureLevelsTextureAddressTextureFormatTextureReadTextureFetchLoadIndexedsourceStoreIndexedAtomicoperationorderAppendacceptedTileBarrierTilePublishTileCollectiveoperatorresultsTileLengthTileLaneTileLoadSubgroupargumentPrintCallargumentsmemorymemory_useerrorViewLoadRayQueryscenedirectionminimummaximumcull_back_facesConstantFunctionAddressPositionAddressBufferStrideIndexUniformLoadLocalslotStoreLocalLoadLocalIndexedStoreLocalIndexedUnaryaBinarybIntegerDividesrcdivisorCastMathargsSelectconditionIfyesnoLooptestbodyBreakContinueScopeExitRaiseCleanupcomponentend_componentvalue_irentry_originlocalsinputsoutputscodefunction_irfalliblesource_originparametersreductionsource_wordtarget_wordreduction_specfieldscustom_reductionsource_typeprojectidentitycombineMapReduceCustomReduceCustomScanhead_wordCustomSegmentedReduceSegmentedReduceScanExclusiveCompactflagsflag_wordcount_wordStableSortkeyskeywidthinputpublishedstage_irprefixboundary_beforeoperation_sourcereadswritescross_accessprefix_guaranteeselement_guaranteestilesreduction_kernel_irstageinvariant_endinitialize_endproject_endinvariantsprojectedinitialleftrighttexture_bindingdimensionformatsame_lengthprogram_irinterfacesource_stagesaccelerationstexturesprefix_requirementselement_requirementslength_requirementsstagesresourcestypesprogramsresource_programprogramapplication_irfunctionsimportsmodule_irexportssource_definitionmoduledefinitionsource_pathsource_sha256source_bytesspan_unitspan_rangestart_byteend_bytecolumn_unitposition_basestartendpath_utf16path_bytessource_declarationdeclarationrepresentationinline_sitedomain_sitetransitionsource_syntaxsyntaxinlined_at_orderinlined_atdomain_path_orderdomain_pathvalue_entryparameter_index_basecapture_parameter_startcapturesvalue_captureoperation_originstage_for_boundexpressionevaluationstage_for_iterationreturnedcallsexpansionexpression_reuse_inputinput_resultslocal_read_forward_inputresult_indexresult_countindexed_store_read_forward_inputstorereadinput_read_forwardinput_indexreduction_input_read_forwardrolecomponent_indexeliminated_valueresult_typesinteger_division_resultseliminated_private_writecomponent_countindex_typebyte_offsetlower_bitsupper_bitsreasontriggercpu_texture_samplesampledefinition_instanceinteger_division_inputsexpression_reuseretainedreusedlocal_read_forwardresult_index_baseindexed_store_read_forwardindexed_read_reuselocal_input_forwardinput_index_basereduction_input_forwardcomponent_index_baseeliminated_operationsoperationsempty_map_removalstage_fusioninteger_division_result_pruneoutput_resultsreduction_uniform_extractpartitionuniform_operand_countunary_constant_foldinput_bitsresult_bitsbinary_constant_foldresult_scalarleft_bitsright_bitsleft_component_indexleft_component_countright_component_indexright_component_countcast_constant_foldsource_scalartarget_scalarbitcast_constant_foldminmax_known_valueinterval_orderinterval_boundsleft_rangesright_rangesleft_constant_presentright_constant_presentsame_valuebasiscomparison_known_valuefalse_possibletrue_possiblemodule_constant_evaluationstage_constant_evaluationstage_if_selectionstage_for_expansionstatementcounterfirstlastiterationsdomain_entrycontextstage_constant_referencedomain_call_literalcalldeclaration_referencecontract_conditionF32U32I32BoolU64I64F64U8I8U16I16ValueReadWriteInOutAtomicRelaxedAcquireReleaseAcquireReleaseEqualNotEqualLessGreaterLessEqualGreaterEqualReduceSumScanExclusiveSumReduceMinReduceMaxScanExclusiveMinScanExclusiveMaxReduceBitAndReduceBitOrReduceBitXorScanExclusiveBitAndScanExclusiveBitOrScanExclusiveBitXorLaneSizeIdElectAnyAllCountPrefixCountBroadcastFirstShuffleShuffleXorShuffleUpShuffleDownSumExclusiveSumMinMaxBitAndBitOrBitXorExclusiveBitAndExclusiveBitOrExclusiveBitXorFloatNegateSignedNegateUnsignedNegateLogicalNotBitNotBitcastAbsFloorSinCosPowExpLogExp2Log2SqrtMinMaxCeilSumMinMaxBitAndBitOrBitXorAscendingDescendingComputeCpuGpuutf8_bytehalf_openunicode_scalaroutermost_firstdirectindexedinclusivescalar_numericfloat_bit_orderstatementexpressionplaceparametersourcecompiled_interfaceexpandedcompiledvaluequotientremaindersourceleftrightquotientremainderTextureStoreparallel_indexclear_prefixapplication_entryapplication_entry_callframe_error_receiverframe_error_contextframe_createframe_readinessframe_failure_exitframe_destroydataset_allocatedataset_initialize_cursordataset_initialize_conditiondataset_initialize_calldataset_initialize_writedataset_initialize_advancedataset_initialize_loopdataset_bind_slotsdataset_assign_slotsdataset_releasedataset_drop_cursordataset_drop_conditiondataset_drop_indexdataset_drop_element_readdataset_drop_advancedataset_drop_loopuser_owned_dropconditional_drop_branchconditional_drop_conditionvariant_drop_branchvariant_drop_conditiondataset_resize_filldataset_resize_calldataset_addressdataset_storage_addressdataset_root_addressdataset_offset_addressdataset_write_addressdataset_access_layoutdataset_field_layoutdataset_projection_addressdataset_uploaddataset_downloadapplication_domain_calldomain_entrydomain_call_literaldomain_part_calldataset_call_argumentdataset_borrow_stride_castcpu_texture_samplearray_parameter_storeinteger_division_pairexpression_reuselocal_read_forwardindexed_store_read_forwardindexed_read_reuseunused_operationsempty_map_removalstage_fusioninteger_division_result_prunereduction_uniform_extractunary_constant_foldbinary_constant_foldcast_constant_foldbitcast_constant_foldminmax_known_valuecomparison_known_valuemodule_constant_evaluationstage_constant_evaluationstage_if_selectionstage_for_expansionstage_constant_referencedeclaration_referencecontract_conditiondataset_initialize_completedataset_resize_completedataset_write_completedataset_call_completedataset_element_dropidentityprojectcombineConstantUniformBufferStrideUnaryBinaryCastMathSelectConstantIntegerDividesingleton_rangezero_condition";

const array<u32,600> LABEL_OFFSETS=array<u32,600>(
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
    2148, 2155, 2172, 2178, 2188, 2199, 2212, 2224, 2233, 2243, 2253, 2261, 2272, 2285, 2290, 2293,
    2303, 2313, 2331, 2342, 2356, 2367, 2378, 2388, 2401, 2407, 2423, 2433, 2450, 2461, 2472, 2492,
    2515, 2523, 2536, 2552, 2567, 2577, 2587, 2606, 2614, 2619, 2628, 2650, 2663, 2687, 2699, 2711,
    2743, 2748, 2752, 2770, 2781, 2809, 2813, 2828, 2844, 2856, 2880, 2904, 2919, 2929, 2940, 2950,
    2960, 2966, 2973, 2991, 2997, 3016, 3039, 3055, 3063, 3069, 3087, 3104, 3130, 3148, 3167, 3183,
    3206, 3226, 3247, 3257, 3274, 3286, 3315, 3329, 3354, 3363, 3384, 3403, 3413, 3424, 3444, 3457,
    3466, 3476, 3496, 3516, 3537, 3558, 3576, 3589, 3602, 3623, 3641, 3655, 3670, 3681, 3693, 3714,
    3736, 3746, 3751, 3773, 3787, 3800, 3826, 3851, 3869, 3888, 3897, 3904, 3909, 3913, 3923, 3935,
    3942, 3966, 3985, 3989, 4010, 4028, 4031, 4034, 4037, 4041, 4044, 4047, 4050, 4052, 4054, 4057,
    4060, 4065, 4069, 4074, 4079, 4085, 4092, 4099, 4106, 4120, 4125, 4133, 4137, 4144, 4153, 4165,
    4174, 4190, 4199, 4208, 4224, 4240, 4252, 4263, 4275, 4294, 4312, 4331, 4335, 4339, 4341, 4346,
    4349, 4352, 4357, 4368, 4382, 4389, 4399, 4408, 4419, 4422, 4434, 4437, 4440, 4446, 4451, 4457,
    4472, 4486, 4501, 4512, 4524, 4538, 4548, 4554, 4561, 4564, 4569, 4572, 4575, 4578, 4581, 4584,
    4588, 4592, 4596, 4599, 4602, 4606, 4609, 4612, 4615, 4621, 4626, 4632, 4641, 4651, 4658, 4661,
    4664, 4673, 4682, 4696, 4711, 4717, 4724, 4733, 4747, 4762, 4771, 4781, 4786, 4795, 4801, 4819,
    4827, 4835, 4840, 4848, 4857, 4863, 4867, 4872, 4880, 4889, 4901,
    4915, 4927, 4944, 4966, 4986, 5005, 5017, 5032, 5050, 5063, 5079, 5104, 5132, 5155, 5179, 5205,
    5228, 5246, 5266, 5281, 5300, 5322, 5340, 5365, 5385, 5402, 5417, 5440, 5466, 5485, 5507, 5526,
    5545, 5560, 5583, 5603, 5625, 5646, 5667, 5687, 5713, 5727, 5743, 5766, 5778, 5797, 5813, 5834,
    5860, 5878, 5899, 5920, 5936, 5954, 5980, 5998, 6015, 6032, 6044, 6073, 6098, 6117, 6137, 6155,
    6176, 6194, 6216, 6242, 6267, 6285, 6304, 6328, 6349, 6367, 6394, 6417, 6439, 6460, 6480, 6488,
    6495, 6502, 6510, 6517, 6529, 6534, 6540, 6544, 6548, 6554, 6575, 6590, 6604
);

const array<u32,191> SHAPE_OFFSETS=array<u32,191>(
    0, 3, 6, 9, 13, 19, 23, 26, 29, 31, 33, 35, 38, 42, 47, 50,
    54, 57, 59, 61, 65, 70, 75, 80, 81, 82, 86, 90, 95, 98, 102, 104,
    106, 108, 110, 112, 114, 116, 118, 120, 121, 125, 127, 129, 130, 131, 132, 133,
    134, 135, 136, 137, 138, 139, 140, 141, 142, 144, 146, 148, 151, 153, 155, 162,
    168, 173, 178, 183, 188, 196, 203, 210, 217, 227, 234, 237, 242, 248, 252, 256,
    263, 270, 275, 285, 293, 303, 309, 314, 319, 324, 328, 333, 338, 343, 351, 359,
    366, 373, 379, 386, 392, 397, 403, 410, 416, 422, 425, 428, 432, 435, 439, 444,
    447, 450, 458, 465, 470, 474, 481, 482, 484, 486, 489, 493, 497, 502, 509, 513,
    517, 521, 524, 525, 542, 554, 559, 562, 575, 578, 581, 587, 593, 609, 626, 637,
    650, 666, 673, 676, 679, 683, 689, 693, 698, 704, 707, 711, 715, 719, 726, 729,
    732, 734, 737, 740, 743, 747, 751, 754, 758, 762, 765, 768, 770, 774, 779, 788,
    804, 813, 821, 841, 863, 867, 870, 878, 885, 888, 891, 894, 897, 908, 914
);

const array<u32,914> SHAPE_LABELS=array<u32,914>(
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
    247, 257, 258, 259, 260, 261, 262, 263, 264, 265, 266, 267, 268, 269, 270, 271,
    272, 273, 258, 274, 275, 260, 261, 262, 263, 264, 265, 266, 267, 268, 269, 270,
    271, 272, 276, 259, 46, 263, 264, 265, 266, 267, 268, 269, 270, 277, 278, 259,
    46, 17, 263, 264, 265, 266, 267, 268, 269, 270, 279, 280, 259, 46, 281, 282,
    283, 284, 263, 264, 265, 266, 267, 268, 269, 270, 285, 259, 46, 32, 286, 287,
    288, 289, 57, 98, 290, 98, 99, 291, 292, 23, 293, 294, 25, 295, 246, 296,
    297, 298, 95, 299, 42, 300, 301, 302, 95, 42, 303, 301, 302, 95, 304, 305,
    306, 307, 218, 308, 309, 310, 218, 311, 312, 313, 42, 314, 17, 13, 42, 314,
    17, 315, 316, 317, 13, 42, 4294967295, 318, 319, 99, 320, 321, 322, 323, 324, 259,
    46, 325, 91, 92, 326, 327, 328, 329, 330, 327, 218, 331, 330, 327, 218, 332,
    327, 328, 333, 334, 327, 179, 335, 336, 327, 179, 337, 327, 338, 339, 327, 246,
    340, 246, 341, 327, 299, 342, 343, 327, 344, 112, 345, 346, 292, 112, 13, 347,
    348, 336, 310, 315, 349, 292, 112, 13, 350, 351, 352, 348, 336, 353, 354, 355,
    356, 310, 315, 327, 357, 292, 358, 359, 347, 348, 336, 310, 315, 360, 292, 358,
    359, 93, 336, 310, 315, 361, 292, 112, 13, 362, 363, 364, 365, 366, 367, 368,
    348, 369, 336, 353, 354, 355, 356, 310, 315, 370, 292, 112, 13, 362, 363, 364,
    365, 366, 367, 368, 348, 371, 372, 336, 353, 354, 355, 356, 310, 315, 327, 373,
    259, 22, 338, 374, 292, 338, 375, 161, 23, 293, 295, 246, 296, 327, 376, 377,
    378, 379, 380, 381, 327, 382, 383, 297, 384, 32, 327, 385, 386, 293, 387, 274,
    327, 388, 274, 327, 263, 264, 265, 266, 267, 268, 269, 270,
    505, 55, 96, 23, 98, 99
);

const array<u32,22> ENUM_LABELS=array<u32,22>(
    389, 400, 405, 409, 415, 427, 450, 456, 469, 475, 477, 480, 489, 493, 495, 497,
    500, 503, 506, 585, 588, 597
);

address at(address bytes,u64 offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}
u32 word_at(address base,u64 index) on cpu {
    return unsafe_position<u32>(at(base,index*4u64));
}

u8 ir_hex_digit(u32 nibble) on cpu {
    return u8(nibble<10 ? 48+nibble : 87+nibble);
}

void write_u64(IrSink sink,u64 value) on cpu requires nonzero(sink.append) {
    array<u8,20> digits=array<u8,20>(u8(48));
    let data=address_of(digits[0]);
    u64 cursor=20u64;
    u64 remaining=value;
    while(cursor>0u64){
        cursor-=1u64;
        unsafe_position<u8>(at(data,cursor))=u8(48u64+remaining%10u64);
        remaining/=10u64;
        if(remaining==0u64){break;}
    }
    sink.append(sink.context,at(data,cursor),20u64-cursor);
}

void write_quoted(IrSink sink,address input,u64 count) on cpu requires nonzero(sink.append) {
    array<u8,6> escape=array<u8,6>(u8(34),u8(0),u8(48),u8(48),u8(0),u8(0));
    address encoded=address_of(escape[0]);
    sink.append(sink.context,encoded,1u64);
    u64 start=0u64;
    u64 index=0u64;
    while(index<count){
        u8 byte=unsafe_position<u8>(at(input,index));
        if(byte<u8(32)||byte==u8(34)||byte==u8(92)){
            if(start<index){sink.append(sink.context,at(input,start),index-start);}
            escape[0]=u8(92);
            u64 length=2u64;
            if(byte==u8(34)||byte==u8(92)){escape[1]=byte;}
            else if(byte==u8(10)){escape[1]=u8(110);}
            else if(byte==u8(13)){escape[1]=u8(114);}
            else if(byte==u8(9)){escape[1]=u8(116);}
            else{
                escape[1]=u8(117);
                escape[4]=ir_hex_digit(u32(byte)>>4);
                escape[5]=ir_hex_digit(u32(byte)&15);
                length=6u64;
            }
            sink.append(sink.context,encoded,length);
            start=index+1u64;
        }
        index+=1u64;
    }
    if(start<count){sink.append(sink.context,at(input,start),count-start);}
    escape[0]=u8(34);
    sink.append(sink.context,encoded,1u64);
}

extern "C" void write_generation_reason_wire(u32 reason,IrSink sink) on cpu requires nonzero(sink.append) {
    let offsets=address_of(LABEL_OFFSETS[0]);
    let id=u64(506+reason);
    let start=u64(word_at(offsets,id));
    let end=u64(word_at(offsets,id+1u64));
    let bytes=end-start;
    sink.append(sink.context,address_of(bytes),8u64);
    sink.append(sink.context,at(address_of(LABEL_TEXT[0]),start),bytes);
}
void write_label(IrSink sink,u32 id) on cpu requires nonzero(sink.append) {
    let offsets=address_of(LABEL_OFFSETS[0]);
    let start=u64(word_at(offsets,u64(id)));
    let end=u64(word_at(offsets,u64(id)+1u64));
    write_quoted(sink,at(address_of(LABEL_TEXT[0]),start),end-start);
}

void literal<const N:u32>(IrSink sink,read array<u8,N> text) on cpu
    requires nonzero(sink.append) {
    sink.append(sink.context,address_of(text[0]),u64(N));
}

void hex_word(IrSink sink,u64 word) on cpu requires nonzero(sink.append) {
    array<u8,18> text="0x0000000000000000";
    let data=address_of(text[0]);
    u64 index=18u64;
    while(index>2u64){
        index-=1u64;
        let nibble=(word>>((17u64-index)*4u64))&15u64;
        unsafe_position<u8>(at(data,index))=u8(nibble<10u64 ? 48u64+nibble : 87u64+nibble);
    }
    literal(sink,"\"");
    sink.append(sink.context,data,18u64);
    literal(sink,"\"");
}

struct OptionalSourceSpan { SourceSpan span; u32 present; };

void write_source_point(IrSink sink,SourcePoint point) on cpu requires nonzero(sink.append) {
    literal(sink,"{\"line\":");
    write_u64(sink,point.line);
    literal(sink,",\"column\":");
    write_u64(sink,point.column);
    literal(sink,"}");
}

IrValue protocol_field(u32 shape,u32 key,u64 scalar) on cpu {
    if(key==263){return enumeration(11,0u64);}
    if(key==264){return enumeration(11,1u64);}
    if(key==267){return enumeration(11,2u64);}
    if(key==268){return number(1u64);}
    if(key==281||key==283){return enumeration(11,3u64);}
    if(key==286||key==330||key==334||key==336){return number(0u64);}
    if(key==363){return enumeration(11,6u64);}
    if(key==362){
        if(shape==178){return enumeration(11,7u64);}
        if(scalar==3u64){return nil();}
        return enumeration(11,scalar==0u64||scalar==6u64 ? 8u64 : 7u64);
    }
    if(key==17&&shape==156){return enumeration(11,4u64);}
    if(key==17&&shape==157){return enumeration(11,5u64);}
    return missing();
}

OptionalSourceSpan resolve_shape_span(read IrFields fields,cfn<IrFields,IrValue> project) on cpu
    requires nonzero(project) {
    let zero=SourcePoint(0u64,0u64,0u64);
    let none=OptionalSourceSpan(SourceSpan(zero,zero),0);
    let s=fields.shape;
    if(s==140){return OptionalSourceSpan(source_span(fields.values[4].data,fields.values[5].word,fields.values[6].word),1);}
    if(s==141){return OptionalSourceSpan(source_span(fields.values[5].data,fields.values[6].word,fields.values[7].word),1);}
    if(s==142){
        if(fields.values[0].kind!=ValueKind::Record){return none;}
        let orig=project(fields.values[0]);
        return OptionalSourceSpan(source_span(orig.values[4].data,fields.values[2].word,fields.values[3].word),1);
    }
    if(s==143){
        if(fields.values[1].kind!=ValueKind::Record){return none;}
        let orig=project(fields.values[1]);
        return OptionalSourceSpan(source_span(orig.values[4].data,fields.values[4].word,fields.values[5].word),1);
    }
    if(s==144){
        let orig=project(fields.values[1]);
        return OptionalSourceSpan(source_span(orig.values[4].data,fields.values[5].word,fields.values[6].word),1);
    }
    if(s==188){
        let decl=project(fields.values[0]);
        return OptionalSourceSpan(source_span(decl.values[5].data,fields.values[2].word,fields.values[3].word),1);
    }
    return none;
}

void write_fields(IrFields fields,IrSink sink,IrHost host) on cpu requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    let shapes=address_of(SHAPE_OFFSETS[0]);
    let keys=address_of(SHAPE_LABELS[0]);
    let start=u64(word_at(shapes,u64(fields.shape)));
    let kind=word_at(keys,start);
    let values=address_of(fields.values[0]);
    let count=u64(word_at(shapes,u64(fields.shape)+1u64))-start-1u64;
    let span=resolve_shape_span(fields,host.project);
    let tuple=kind==0;
    bool separated=!tuple&&kind!=0xffffffff;
    if(tuple){literal(sink,"[");}
    else{
        literal(sink,"{");
        if(separated){
            literal(sink,"\"kind\":");
            write_label(sink,kind);
        }
    }
    u64 index=0u64;
    u64 data_index=0u64;
    while(index<count){
        let key=word_at(keys,start+index+1u64);
        if(!tuple&&(key==269||key==270)){
            if(separated){literal(sink,",");}
            write_label(sink,key);
            literal(sink,":");
            if(span.present!=0){write_source_point(sink,key==269 ? span.span.first : span.span.last);}
            else{literal(sink,"null");}
            separated=true;
            index+=1u64;
            continue;
        }
        IrValue value=tuple ? missing() : protocol_field(fields.shape,key,fields.values[2].word);
        if(value.kind==ValueKind::Missing){
            value=unsafe_position<IrValue>(at(values,data_index*size_of<IrValue>()));
            data_index+=1u64;
            if(!tuple&&key==262){value=number(value.word);}
        }
        if(value.kind!=ValueKind::Missing){
            if(separated){literal(sink,",");}
            if(!tuple){
                write_label(sink,key);
                literal(sink,":");
            }
            write_value(value,sink,host);
            separated=true;
        }
        index+=1u64;
    }
    if(tuple){literal(sink,"]");}else{literal(sink,"}");}
}

extern "C" void write_report_item(IrValue value,u64 ordinal,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    if(ordinal!=0u64){literal(sink,",");}
    write_value(value,sink,host);
}

const array<u32,50> EMPTY_INSTRUCTION_SHAPES=array<u32,50>(0,0,0,0,0,0,0,0,0,0,0,0,74,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,105,106,0,108,0,0,0);

IrValue nil() on cpu {return IrValue(address(),0u64,0u64,ValueKind::Null,0);}
IrValue missing() on cpu {return IrValue(address(),0u64,0u64,ValueKind::Missing,0);}
IrValue number(u64 n) on cpu {return IrValue(address(),n,0u64,ValueKind::Number,0);}
IrValue enumeration(u32 role,u64 n) on cpu {return IrValue(address(),n,0u64,ValueKind::Label,role);}
IrValue record(Node node,u32 role) on cpu {return IrValue(node.data,0u64,0u64,ValueKind::Record,role);}
IrValue raw_type(Node node) on cpu {
    return node.data==address() ? nil() : IrValue(node.data,0u64,0u64,ValueKind::Raw,0);
}
IrValue hex_value(u64 n) on cpu {return IrValue(address(),n,0u64,ValueKind::Hex,0);}
IrValue text_span(Span s) on cpu {return IrValue(s.data,s.count,0u64,ValueKind::Text,0);}
IrValue span_value(Span span,ValueKind kind,u32 role) on cpu {
    return IrValue(span.data,span.count,span.stride,kind,role);
}
IrValue registers(Span span) on cpu {return span_value(span,ValueKind::RegisterList,0);}
IrValue instructions(Span span) on cpu {return span_value(span,ValueKind::InstructionList,0);}
IrValue record_list(Span span,u32 role) on cpu {return span_value(span,ValueKind::RecordList,role);}
IrValue optional_register(Span span) on cpu {
    return span.count==0u64 ? nil() : number(codec.ir_dataflow::word_at(span,0u64));
}
IrValue optional_u32(Span span) on cpu {
    return span.count==0u64 ? nil() : number(u64(unsafe_position<u32>(span.data)));
}
IrValue components(Span registers,Span offsets) on cpu {
    return IrValue(registers.data,registers.count,address_bits(offsets.data),ValueKind::ComponentList,u32(registers.stride));
}
IrFields empty_row(u32 shape) on cpu {
    array<IrValue,18> values;
    for(i in 0..18){values[i]=missing();}
    return IrFields(values,shape,0);
}
IrFields row<const N:u32>(u32 shape,read array<IrValue,N> values) on cpu {
    IrFields out=empty_row(shape);
    for(i in 0..N){out.values[i]=values[i];}
    out.used=N;
    return out;
}

IrFields instruction_row(View v,InstructionDetails extra,IrHost host) on cpu requires nonzero(host.ir.inspect) {
    if(v.tag==OP_TEXTURE_BINDING_ADDRESS){return row(64,array<IrValue,2>(number(v.a),record(v.left,18)));}
    if(v.tag==OP_TEXTURE_SAMPLE){return row(62,array<IrValue,4>(registers(v.first),record(v.left,18),registers(v.second),number(v.a)));}
    if(v.tag==OP_TEXTURE_SIZE){return row(63,array<IrValue,3>(registers(v.first),record(v.left,18),number(v.a)));}
    if(v.tag==OP_TEXTURE_LEVELS){return row(65,array<IrValue,2>(number(v.a),record(v.left,18)));}
    if(v.tag==OP_TEXTURE_ADDRESS){return row(66,array<IrValue,2>(number(v.a),record(v.left,18)));}
    if(v.tag==OP_TEXTURE_FORMAT){return row(67,array<IrValue,2>(number(v.a),record(v.left,18)));}
    if(v.tag==OP_TEXTURE_READ){return row(68,array<IrValue,5>(number(v.a),record(v.left,18),registers(v.first),number(v.b),number(v.c)));}
    if(v.tag==OP_TEXTURE_FETCH){return row(69,array<IrValue,4>(registers(v.first),record(v.left,18),registers(v.second),number(v.a)));}
    if(v.tag==OP_TEXTURE_STORE){return row(189,array<IrValue,3>(record(v.left,18),registers(v.first),registers(v.second)));}
    if(v.tag==OP_LOAD_INDEXED){return row(70,array<IrValue,4>(number(v.a),record(v.left,8),number(v.b),number(v.c)));}
    if(v.tag==OP_STORE_INDEXED){return row(71,array<IrValue,4>(record(v.left,8),number(v.a),number(v.c),number(v.b)));}
    if(v.tag==OP_ATOMIC){return row(72,array<IrValue,7>(optional_register(v.first),extra.detail,record(v.left,8),number(v.a),optional_register(v.second),IrValue(v.right.data,0u64,0u64,ValueKind::AtomicOperation,0),enumeration(2,v.d)));}
    if(v.tag==OP_APPEND){return row(73,array<IrValue,4>(number(v.a),number(v.c),IrValue(address(),v.b,v.d,ValueKind::Prefix,0),components(v.first,v.second)));}
    if(v.tag==OP_TILE_PUBLISH){return row(75,array<IrValue,2>(number(v.a),components(v.first,v.second)));}
    if(v.tag==OP_TILE_COLLECTIVE){return row(76,array<IrValue,3>(extra.detail,number(v.a),components(v.first,v.second)));}
    if(v.tag==OP_TILE_LENGTH){return row(77,array<IrValue,1>(number(v.a)));}
    if(v.tag==OP_TILE_LANE){return row(78,array<IrValue,1>(number(v.a)));}
    if(v.tag==OP_TILE_LOAD){return row(79,array<IrValue,4>(number(v.a),number(v.b),number(v.c),number(v.d)));}
    if(v.tag==OP_SUBGROUP){return row(80,array<IrValue,4>(number(v.a),enumeration(5,v.c),optional_register(v.first),optional_register(v.second)));}
    if(v.tag==OP_PRINT){return row(81,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==OP_INVOKE){
        let call=host.ir.inspect(v.left);
        return row(82,array<IrValue,7>(record(call.left,11),record_list(call.first,16),record_list(call.second,17),extra.detail,raw_type(call.right),registers(v.first),optional_register(v.second)));}
    if(v.tag==OP_VIEW_LOAD){return row(83,array<IrValue,5>(number(v.a),registers(v.first),number(v.b),record(v.left,7),number(v.c)));}
    if(v.tag==OP_RAY_QUERY){
        let cull=v.right.data==address() ? nil() : number(host.ir.inspect(v.right).a);
        return row(84,array<IrValue,7>(number(v.c),registers(v.second),registers(host.ir.inspect(v.left).first),number(v.a),number(v.b),cull,span_value(v.first,ValueKind::RayResult,0)));}
    if(v.tag==OP_CONSTANT){return row(85,array<IrValue,3>(number(v.a),enumeration(0,v.c),IrValue(address(),v.b,0u64,ValueKind::Hex,0)));}
    if(v.tag==OP_FUNCTION_ADDRESS){return row(86,array<IrValue,2>(number(v.a),record(v.left,11)));}
    if(v.tag==OP_POSITION_ADDRESS){return row(87,array<IrValue,2>(number(v.a),record(v.left,10)));}
    if(v.tag==OP_BUFFER_STRIDE){return row(88,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==OP_INDEX_VALUE){return row(89,array<IrValue,1>(number(v.a)));}
    if(v.tag==OP_UNIFORM){return row(90,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==OP_LOAD_LOCAL){return row(91,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==OP_STORE_LOCAL){return row(92,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==OP_LOAD_LOCAL_INDEXED){return row(93,array<IrValue,5>(number(v.a),number(v.b),number(v.c),number(v.d),number(u64(unsafe_position<u32>(v.first.data)))));}
    if(v.tag==OP_STORE_LOCAL_INDEXED){return row(94,array<IrValue,5>(number(v.a),number(v.b),number(v.c),number(u64(unsafe_position<u32>(v.first.data))),number(v.d)));}
    if(v.tag==OP_LOAD){return row(95,array<IrValue,4>(number(v.a),number(v.b),number(v.c),number(v.d)));}
    if(v.tag==OP_STORE){return row(96,array<IrValue,4>(number(v.a),number(v.b),number(v.c),number(v.d)));}
    if(v.tag==OP_UNARY){return row(97,array<IrValue,3>(number(v.a),enumeration(6,v.c),number(v.b)));}
    if(v.tag==OP_BINARY){return row(98,array<IrValue,4>(number(v.a),record(v.right,21),number(v.b),number(v.c)));}
    if(v.tag==OP_INTEGER_DIVIDE){return row(99,array<IrValue,3>(record(v.right,22),number(v.a),record(v.left,23)));}
    if(v.tag==OP_CAST){return row(100,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==OP_MATH){return row(101,array<IrValue,3>(number(v.a),enumeration(7,v.b),registers(v.first)));}
    if(v.tag==OP_SELECT_VALUE){return row(102,array<IrValue,4>(number(v.a),number(v.b),number(v.c),number(v.d)));}
    if(v.tag==OP_BRANCH){return row(103,array<IrValue,3>(number(v.a),instructions(v.first),instructions(v.second)));}
    if(v.tag==OP_LOOP_VALUE){return row(104,array<IrValue,3>(instructions(v.first),number(v.a),instructions(v.second)));}
    if(v.tag==OP_SCOPE){return row(107,array<IrValue,1>(instructions(v.first)));}
    if(v.tag==OP_RAISE){return row(109,array<IrValue,1>(number(v.a)));}
    if(v.tag==OP_CLEANUP){return row(110,array<IrValue,2>(extra.detail,instructions(v.first)));}

    return empty_row(word_at(address_of(EMPTY_INSTRUCTION_SHAPES[0]),u64(v.tag)));
}

IrFields atomic_row(View v) on cpu {
    let shapes=array<u32,11>(39,30,31,32,33,
        40,34,35,36,37,38);
    let shape=word_at(address_of(shapes[0]),u64(v.tag));
    if(v.tag==0){return empty_row(shape);}
    if(v.tag==5){return row(shape,array<IrValue,3>(number(v.a),number(v.b),enumeration(2,v.c)));}
    return row(shape,array<IrValue,1>(number(v.a)));
}

struct NativePrefix { usize binding; u32 word; };
struct NativeLocal { usize end; address ty; };
struct NativeReduction { usize source; u32 source_word; usize target; u32 target_word; };
struct NativeTileSource { u32 tag; usize binding; u32 word; };
struct NativeTileHead { NativeTileSource source; u32 width; u32 pad; };
struct NativeResourceProgram { address target; address program_ptr; };
struct NativeOriginCapture { usize parameter; address site; };
struct NativeOperationOrigin { address source_site; address generated_origin; };
struct NativeExpressionReuse { u32 result; u8 paired_input; NativeOperationOrigin origin; };
struct NativeLocalReadForward { usize result_index; usize result_count; u32 result; NativeOperationOrigin origin; };
struct NativeIndexedStoreReadForward { usize result_index; usize result_count; u32 result; NativeOperationOrigin store; NativeOperationOrigin read; };
const u32 N_OPERATION=19;
const u32 N_BINARY_OP=33;
const u32 N_SORT_KEY=42;

IrFields operation_row(address op,View v) on cpu {
    if(v.tag==0){return empty_row(118);}
    if(v.tag==1){return row(119,array<IrValue,1>(record(Node(op,0),30)));}
    if(v.tag==2){return row(120,array<IrValue,1>(record(v.left,31)));}
    if(v.tag==3){return row(121,array<IrValue,2>(record(v.left,31),optional_u32(v.second)));}
    if(v.tag==4){return row(122,array<IrValue,3>(record(v.left,31),number(u64(unsafe_position<u32>(v.second.data))),IrValue(address(),v.c,v.d,ValueKind::Prefix,0)));}
    if(v.tag==5){return row(123,array<IrValue,3>(record(Node(op,0),30),number(u64(unsafe_position<u32>(v.second.data))),record(Node(at(v.second.data,8u64),0),0)));}
    if(v.tag==6){return row(124,array<IrValue,4>(record(Node(at(op,8u64),0),29),raw_type(v.left),enumeration(8,u64(unsafe_position<u32>(v.right.data))),optional_u32(v.second)));}
    if(v.tag==7){return row(125,array<IrValue,6>(number(v.a),number(v.c),number(v.d),number(v.b),number(codec.ir_dataflow::word_at(v.first,0u64)),number(u64(unsafe_position<u32>(v.second.data)))));}
    return row(126,array<IrValue,3>(number(v.a),number(v.b),record_list(v.second,33)));
}

IrFields indexed_row(View v) on cpu {
    if(v.tag==0){return row(11,array<IrValue,2>(number(v.a),number(v.b)));}
    if(v.tag==1){return row(12,array<IrValue,3>(registers(v.first),number(v.a),record(v.left,7)));}
    if(v.tag==2){return row(13,array<IrValue,4>(registers(v.first),number(v.a),number(v.b),record_list(v.second,6)));}
    return row(14,array<IrValue,2>(number(v.a),number(v.b)));
}

TileSummary inspect_tile(address tile) on cpu {
    let head=unsafe_position<NativeTileHead>(tile);
    return TileSummary(head.source.tag,head.source.binding,head.source.word,at(tile,size_of<NativeTileHead>()),head.width);
}

IrFields project_native_record(IrValue value,cfn<IrFields,IrValue> project) on cpu requires nonzero(project) {
    let role=value.role;
    if(role==0||role==1){
        let p=unsafe_position<NativePrefix>(value.data);
        return row(role,array<IrValue,2>(number(p.binding),number(u64(p.word))));
    }
    if(role==26){
        let local=unsafe_position<NativeLocal>(value.data);
        return row(112,array<IrValue,2>(number(local.end),raw_type(Node(local.ty,0))));
    }
    if(role==29){
        let red=unsafe_position<NativeReduction>(value.data);
        return row(115,array<IrValue,4>(number(red.source),number(u64(red.source_word)),number(red.target),number(u64(red.target_word))));
    }
    if(role==34){
        let tile=unsafe_position<NativeTileHead>(value.data);
        let source=address_of(unsafe_position<NativeTileHead>(value.data).source);
        return row(128,array<IrValue,3>(record(Node(source,0),35),raw_type(Node(at(value.data,size_of<NativeTileHead>()),0)),number(u64(tile.width))));
    }
    if(role==35){
        let ts=unsafe_position<NativeTileSource>(value.data);
        if(ts.tag==0){return row(129,array<IrValue,2>(number(ts.binding),number(u64(ts.word))));}
        return empty_row(130);
    }
    if(role==42){
        let rp=unsafe_position<NativeResourceProgram>(value.data);
        return row(137,array<IrValue,2>(enumeration(10,u64(unsafe_position<u32>(rp.target))),record(Node(rp.program_ptr,0),40)));
    }
    if(role==51){
        let oc=unsafe_position<NativeOriginCapture>(value.data);
        if(oc.site==address()){return row(146,array<IrValue,2>(number(oc.parameter),nil()));}
        return row(146,array<IrValue,2>(number(oc.parameter),record(Node(oc.site,0),49)));
    }
    if(role==55){
        let er=unsafe_position<NativeExpressionReuse>(value.data);
        IrValue inputs=er.paired_input!=u8(0)
            ? IrValue(address(),2u64,4u64,ValueKind::LabelList,15)
            : IrValue(value.data,1u64,4u64,ValueKind::LabelList,15);
        let origin=address_of(unsafe_position<NativeExpressionReuse>(value.data).origin);
        return row(150,array<IrValue,3>(enumeration(15,u64(er.result)),inputs,record(Node(origin,0),52)));
    }
    if(role==56){
        let lr=unsafe_position<NativeLocalReadForward>(value.data);
        let origin=address_of(unsafe_position<NativeLocalReadForward>(value.data).origin);
        return row(151,array<IrValue,4>(number(lr.result_index),number(lr.result_count),enumeration(15,u64(lr.result)),record(Node(origin,0),52)));
    }
    if(role==57){
        let ir=unsafe_position<NativeIndexedStoreReadForward>(value.data);
        let store=address_of(unsafe_position<NativeIndexedStoreReadForward>(value.data).store);
        let read_origin=address_of(unsafe_position<NativeIndexedStoreReadForward>(value.data).read);
        return row(152,array<IrValue,5>(number(ir.result_index),number(ir.result_count),enumeration(15,u64(ir.result)),record(Node(store,0),52),record(Node(read_origin,0),52)));
    }
    return project(value);
}

IrFields project_record(IrValue value,IrHost host) on cpu
    requires nonzero(host.project) requires nonzero(host.ir.inspect) {
    let role=value.role;
    if(role==6){
        let v=codec.ir_dataflow::inspect_c_node(Node(value.data,N_MEMORY_ALIAS));
        if(v.tag==0){return row(7,array<IrValue,2>(number(v.a),number(v.b)));}
        return row(8,array<IrValue,1>(number(v.a)));
    }
    if(role==7){
        let v=host.ir.inspect(Node(value.data,N_STRIDE));
        if(v.tag==0){return row(9,array<IrValue,1>(number(v.a)));}
        return row(10,array<IrValue,1>(registers(v.first)));
    }
    if(role==8){return indexed_row(host.ir.inspect(Node(value.data,N_INDEXED)));}
    if(role==9){
        let v=host.ir.inspect(Node(value.data,N_STORAGE));
        if(v.tag==0){return row(7,array<IrValue,2>(number(v.a),number(v.b)));}
        return indexed_row(host.ir.inspect(v.left));
    }
    if(role==10){
        let v=host.ir.inspect(Node(value.data,N_REFERENCE));
        return row(15,array<IrValue,3>(record(v.left,9),optional_register(v.first),number(v.a)));
    }
    if(role==11){
        let v=host.ir.inspect(Node(value.data,N_TARGET));
        if(v.tag==0){return row(16,array<IrValue,2>(text_span(v.first),text_span(v.second)));}
        if(v.tag==1){return row(17,array<IrValue,1>(text_span(v.first)));}
        return row(18,array<IrValue,1>(number(v.a)));
    }
    if(role==17){
        let v=codec.ir_dataflow::inspect_c_node(Node(value.data,N_MEMORY_EFFECT));
        return row(28,array<IrValue,2>(record(v.left,6),enumeration(1,v.a)));
    }
    if(role==18){
        let v=host.ir.inspect(Node(value.data,N_TEXTURE));
        return row(29,array<IrValue,3>(number(v.a),optional_register(v.second),optional_register(v.first)));
    }
    if(role==21){
        let code=codec.ir_dataflow::inspect_c_node(Node(value.data,N_BINARY_OP)).tag;
        if(code<7){return empty_row(43+code);}
        if(code<13){return row(56,array<IrValue,1>(enumeration(3,u64(code-7))));}
        return empty_row(37+code);
    }
    if(role==22){
        let v=codec.ir_dataflow::inspect_c_node(Node(value.data,N_DIVISION));
        if(v.tag==0){return row(57,array<IrValue,1>(number(v.a)));}
        if(v.tag==1){return row(58,array<IrValue,1>(number(v.a)));}
        return row(59,array<IrValue,2>(number(v.a),number(v.b)));
    }
    if(role==23){
        let v=codec.ir_dataflow::inspect_c_node(Node(value.data,N_DIVISOR));
        if(v.tag==0){return row(60,array<IrValue,1>(hex_value(v.a)));}
        return row(61,array<IrValue,1>(number(v.a)));
    }
    if(role==30){
        let v=host.ir.inspect(Node(value.data,N_OPERATION));
        return row(116,array<IrValue,3>(record(Node(at(value.data,8u64),0),29),raw_type(v.left),enumeration(8,u64(unsafe_position<u32>(v.right.data)))));
    }
    if(role==32){return operation_row(value.data,host.ir.inspect(Node(value.data,N_OPERATION)));}
    if(role==33){
        let v=host.ir.inspect(Node(value.data,N_SORT_KEY));
        return row(127,array<IrValue,3>(number(v.a),enumeration(0,u64(v.tag)),enumeration(9,v.d)));
    }
    if(role==39){
        let v=host.ir.inspect(Node(value.data,N_LENGTH_RELATION));
        return row(134,array<IrValue,2>(number(v.a),number(v.b)));
    }
    return project_native_record(value,host.project);
}

void write_instruction(address instruction,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    let extra=host.instruction(instruction);
    IrFields fields=instruction_row(host.ir.inspect(Node(instruction,N_INSTRUCTION)),extra,host);
    let values=address_of(fields.values[0]);
    unsafe_position<IrValue>(at(values,u64(fields.used)*size_of<IrValue>()))=extra.source;
    unsafe_position<IrValue>(at(values,(u64(fields.used)+1u64)*size_of<IrValue>()))=extra.generated;
    write_fields(fields,sink,host);
}

void write_borrowed_list(IrValue value,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    literal(sink,"[");
    u64 index=0u64;
    while(index<value.word){
        if(index!=0u64){literal(sink,",");}
        if(value.kind==ValueKind::ComponentList){
            let offset=unsafe_position<u32>(at(unsafe_address(value.detail),index*u64(value.role)));
            let register=unsafe_position<u64>(at(value.data,index*u64(value.role)));
            write_fields(row(111,array<IrValue,2>(number(u64(offset)),number(register))),sink,host);
        }else{
            let item=at(value.data,index*value.detail);
            if(value.kind==ValueKind::InstructionList){write_instruction(item,sink,host);}
            else if(value.kind==ValueKind::RegisterList){write_u64(sink,unsafe_position<u64>(item));}
            else if(value.kind==ValueKind::RawList){host.raw(IrValue(item,0u64,0u64,ValueKind::Raw,value.role),address_of(sink));}
            else if(value.kind==ValueKind::LabelList){
                let start=word_at(address_of(ENUM_LABELS[0]),u64(value.role));
                let tag=value.data==address() ? u32(index+1u64) : (value.detail==1u64 ? u32(unsafe_position<u8>(item)) : unsafe_position<u32>(item));
                write_label(sink,start+tag);
            }
            else{write_fields(project_record(IrValue(item,0u64,0u64,ValueKind::Record,value.role),host),sink,host);}
        }
        index+=1u64;
    }
    literal(sink,"]");
}

void write_value(IrValue value,IrSink sink,IrHost host) on cpu requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    if(value.kind==ValueKind::Null){literal(sink,"null");return;}
    if(value.kind==ValueKind::Boolean){
        if(value.word==0u64){literal(sink,"false");}else{literal(sink,"true");}
        return;
    }
    if(value.kind==ValueKind::Number){write_u64(sink,value.word);return;}
    if(value.kind==ValueKind::Hex){hex_word(sink,value.word);return;}
    if(value.kind==ValueKind::Text){write_quoted(sink,value.data,value.word);return;}
    if(value.kind==ValueKind::Label){
        let start=word_at(address_of(ENUM_LABELS[0]),u64(value.role));
        write_label(sink,start+u32(value.word));
        return;
    }
    if(value.kind==ValueKind::List){
        literal(sink,"[");
        host.visit(value,address_of(sink));
        literal(sink,"]");
        return;
    }
    if(value.kind==ValueKind::Raw){host.raw(value,address_of(sink));return;}
    if(value.kind==ValueKind::Instruction){write_instruction(value.data,sink,host);return;}
    if(value.kind==ValueKind::InstructionList||value.kind==ValueKind::RegisterList||
        value.kind==ValueKind::RecordList||value.kind==ValueKind::ComponentList||
        value.kind==ValueKind::RawList||value.kind==ValueKind::LabelList){
        write_borrowed_list(value,sink,host);return;
    }
    if(value.kind==ValueKind::AtomicOperation){
        write_fields(atomic_row(host.ir.inspect(Node(value.data,N_ATOMIC_OP))),sink,host);return;
    }
    if(value.kind==ValueKind::Prefix){
        write_fields(row(0,array<IrValue,2>(number(value.word),number(value.detail))),sink,host);return;
    }
    if(value.kind==ValueKind::RayResult){
        let result=Span(value.data,value.word,value.detail);
        let shape=value.word==1u64 ? row(41,array<IrValue,1>(number(codec.ir_dataflow::word_at(result,0u64))))
                                   : row(42,array<IrValue,1>(registers(result)));
        write_fields(shape,sink,host);return;
    }
    write_fields(project_record(value,host),sink,host);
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

extern "C" void write_report(IrValue value,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    write_value(value,sink,host);
}

extern "C" u32 write_named_report(IrValue functions,IrText name,IrSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw) requires nonzero(host.ir.inspect) requires nonzero(host.instruction) {
    u64 index=0u64;
    while(index<functions.word){
        let item=at(functions.data,index*functions.detail);
        let fields=project_record(IrValue(item,0u64,0u64,ValueKind::Record,functions.role),host);
        let actual=fields.values[0];
        if(equal(IrText(actual.data,actual.word),name)){
            write_fields(fields,sink,host);
            return 1;
        }
        index+=1u64;
    }
    return 0;
}
