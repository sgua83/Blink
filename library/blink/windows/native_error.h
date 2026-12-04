module blink.windows.native_error;

// The owner lives until native cleanup and the last text consumer finish.
extern "C" address new_native_error(address text,usize length) on cpu;
extern "C" address native_error_text(address owner,address length) on cpu;
extern "C" void drop_native_error(address owner) on cpu;
extern "C" address join_native_errors(address primary,address secondary) on cpu;
extern "C" void consume_native_error_position(address owner,usize base,usize extent) on cpu;
extern "C" u32 native_error_position_consumed(address owner,usize base,usize extent) on cpu;
