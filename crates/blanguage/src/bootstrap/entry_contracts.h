module bootstrap.entry_contracts;
import bootstrap.native_select;

enum WireRootStatus:u32 {
    Ready=0; Overflow=1; Truncated=2; InvalidName=3; Duplicate=4; Trailing=5;
};
struct WireRootBinding {
    RootBinding binding;
    BindingBytes diagnostic;
    WireRootStatus status;
};

// The returned roots borrow the compiled contract bytes and the original image names.
extern "C" WireRootBinding bind_wire_root_contracts(address names,u64 count,BindingBytes input,
    cfn<u32,BindingBytes> valid_text) on cpu requires nonzero(valid_text);
