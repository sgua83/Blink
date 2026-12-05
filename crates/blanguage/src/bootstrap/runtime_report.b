module bootstrap.runtime_report;

address report_offset(address data,usize offset) on cpu {
    return unsafe_address(address_bits(data)+offset);
}

bool report_separator(ReportPart report,usize offset) on cpu {
    let byte=unsafe_position<u8>(report_offset(report.data,offset));
    return byte==u8(32)||byte==u8(9)||byte==u8(10)||byte==u8(13);
}

extern "C" void visit_runtime_libraries(ReportPart report,address context,cfn<void,address,ReportPart> library) on cpu
    requires nonzero(library) {
    usize offset=0u64;
    while(offset<report.bytes){
        while(offset<report.bytes&&report_separator(report,offset)){offset+=1u64;}
        let first=offset;
        while(offset<report.bytes&&!report_separator(report,offset)){offset+=1u64;}
        if(offset!=first){library(context,ReportPart(report_offset(report.data,first),offset-first));}
    }
}
