module bootstrap.native_function_diagnostics;
import bootstrap.names;

enum NativeDiagnostic:u32 {
    MissingCompiledInstance = 1;
    InvalidContractInterface = 2;
    GpuTargetInCpuCall = 3;
    MissingDatasetShape = 4;
    InvalidTextureArgument = 5;
    TaskPositionBorrowed = 6;
    InvalidCpuDatasetBorrowAccess = 7;
    InvalidCpuDatasetAccess = 8;
    IncompatibleDatasetBorrowMode = 9;
    OwnedArgumentUnavailable = 10;
    InvalidNativeCallArgument = 11;
    UnsupportedConditionalResidency = 12;
    TaskCompletionLayoutTooLarge = 13;
    LocalAddressEscape = 14;
    MissingResidencyContract = 15;
    CAbiRequiresFrame = 16;
    NonCpuRangeRequiresFrame = 17;
    MissingPublicExport = 18;
    NonCpuNativeModuleEntry = 19;
    MissingDomainContract = 20;
    UnsupportedDomainResources = 21;
    UnsupportedFrameResourceKind = 22;
};

extern "C" void format_native_function_diagnostic(
    NativeDiagnostic kind, NameBytes detail,
    address context, cfn<void,address,u32,NameBytes> emit
) on cpu requires nonzero(emit);
