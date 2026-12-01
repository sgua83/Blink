module blink.text_core;

// input borrows count bytes; output has room for twice count bytes and does
// not overlap input. The synchronous encoder writes ASCII without retaining
// either address or owning a Frame.
extern "C" void write_hexadecimal(address input,u64 count,address output) on cpu;

struct SourcePoint { u64 line; u64 column; u64 line_start; };
struct SourceSpan { SourcePoint first; SourcePoint last; };
struct SourceLine { SourcePoint point; u64 line_end; };

// Coordinates count lines and Unicode scalars from one. Borrow UTF-8 input
// and use byte offsets at scalar boundaries. Line content excludes LF.
extern "C" SourceSpan source_span(address input, u64 start, u64 end) on cpu;
extern "C" SourceLine source_line(address input, u64 count, u64 offset) on cpu;

// The input is UTF-8. emit appends each borrowed UTF-8 range synchronously.
extern "C" void append_json_string(address input, u64 count, address output,
    cfn<void,address,address,u64> emit) on cpu
    requires nonzero(emit);
