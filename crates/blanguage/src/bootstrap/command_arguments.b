module bootstrap.command_arguments;
import blink.windows.process_core;

CommandArgument argument_at(address arguments, u64 index) on cpu {
    return unsafe_position<CommandArgument>(unsafe_address(address_bits(arguments) + index * size_of<CommandArgument>()));
}

CommandLineSpan path_at(address paths, u64 index) on cpu {
    return unsafe_position<CommandLineSpan>(unsafe_address(address_bits(paths) + index * size_of<CommandLineSpan>()));
}

u8 argument_byte(CommandArgument argument, u64 index) on cpu {
    return unsafe_position<u8>(unsafe_address(address_bits(argument.bytes) + index));
}

bool is_token<const N:u32 in {2,3,4,5,6,7,8,9,10,14,16,21}>(CommandArgument argument, read array<u8,N> token) on cpu {
    if (argument.length != u64(N)) { return false; }
    u32 index = 0;
    while (index < N) {
        if (argument_byte(argument, u64(index)) != token[index]) { return false; }
        index += 1;
    }
    return true;
}

