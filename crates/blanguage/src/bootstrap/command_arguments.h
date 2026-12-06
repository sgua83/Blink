module bootstrap.command_arguments;
import blink.windows.process_core;

CommandArgument argument_at(address arguments, u64 index) on cpu;
CommandLineSpan path_at(address paths, u64 index) on cpu;
u8 argument_byte(CommandArgument argument, u64 index) on cpu;
bool is_token<const N:u32 in {2,3,4,5,6,7,8,9,10,14,16,21}>(CommandArgument argument, read array<u8,N> token) on cpu;