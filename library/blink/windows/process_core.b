module blink.windows.process_core;
import blink.unicode_scalar;

extern "C" address GetCommandLineW() on cpu from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

u16 command_line_at(CommandLineSpan line,u32 index) on cpu {
    return unsafe_position<u16>(unsafe_address(address_bits(line.data)+usize(index)*2));
}

extern "C" CommandLineSpan blink_process_command_line() on cpu {
    address text=GetCommandLineW();
    u32 length=0;
    while (unsafe_position<u16>(unsafe_address(address_bits(text)+usize(length)*2)) != u16(0)) {
        length+=1;
    }
    return CommandLineSpan(text,length);
}

struct CommandLineState {
    u32 next;
    bool quoted;
    u32 slashes;
    bool quote_pending;
    u16 unit;
    bool ended;
};

CommandLineState command_line_unit(CommandLineSpan line,CommandLineState state,bool first) on cpu {
    CommandLineState current=state;
    if (current.slashes != 0) {
        current.slashes-=1; current.unit=u16(92); return current;
    }
    if (current.quote_pending) {
        current.quote_pending=false; current.unit=u16(34); return current;
    }
    while (current.next<line.length) {
        u16 unit=command_line_at(line,current.next);
        current.next+=1;
        if (!current.quoted && (unit == u16(32) || unit == u16(9))) {
            current.ended=true; return current;
        }
        if (unit == u16(34)) {
            if (!first && current.quoted) {
                if (current.next<line.length) {
                    if (command_line_at(line,current.next) == u16(34)) {
                        current.next+=1; current.unit=u16(34); return current;
                    }
                }
            }
            current.quoted=!current.quoted;
        } else if (!first && unit == u16(92)) {
            u32 count=1;
            while (current.next<line.length) {
                if (command_line_at(line,current.next) != u16(92)) { break; }
                current.next+=1; count+=1;
            }
            bool quote=false;
            if (current.next<line.length) { quote=command_line_at(line,current.next) == u16(34); }
            if (quote) {
                u32 pairs=count/2;
                if (pairs != 0) {
                    current.slashes=pairs-1;
                    current.quote_pending=count%2 != 0;
                    if (current.quote_pending) { current.next+=1; }
                    current.unit=u16(92); return current;
                }
                current.next+=1; current.unit=u16(34); return current;
            }
            current.slashes=count-1; current.unit=u16(92); return current;
        } else {
            current.unit=unit; return current;
        }
    }
    current.ended=true;
    return current;
}

u32 command_line_skip_space(CommandLineSpan line, u32 start) on cpu {
    u32 cursor = start;
    while (cursor < line.length) {
        u16 unit = command_line_at(line, cursor);
        if (unit != u16(32) && unit != u16(9)) { break; }
        cursor += 1;
    }
    return cursor;
}

struct DecodedArgument { u32 next; u32 length; };

DecodedArgument decode_argument<const Store:u32>(
    CommandLineSpan line, u32 start, bool first, address output
) on cpu {
    CommandLineState state = CommandLineState(start, false, 0, false, u16(0), false);
    u32 length = 0;
    while (true) {
        state = command_line_unit(line, state, first);
        if (state.ended) { return DecodedArgument(state.next, length); }
        if (Store != 0) {
            unsafe_position<u16>(unsafe_address(address_bits(output) + usize(length) * 2)) = state.unit;
        }
        length += 1;
    }
}

extern "C" CommandLineSizes blink_process_arguments_size(CommandLineSpan line) on cpu {
    DecodedArgument item = decode_argument<0>(line, 0, true, address());
    u32 units = item.length;
    u32 arguments = 1;
    u32 cursor = command_line_skip_space(line, item.next);
    while (cursor < line.length) {
        item = decode_argument<0>(line, cursor, false, address());
        units += item.length;
        arguments += 1;
        cursor = command_line_skip_space(line, item.next);
    }
    return CommandLineSizes(units, arguments);
}

extern "C" void blink_process_arguments_write(
    CommandLineSpan line, CommandLineSizes sizes, address units, address ranges
) on cpu {
    u32 cursor = 0;
    u32 written = 0;
    for (index in 0..sizes.arguments) {
        address output = unsafe_address(address_bits(units) + usize(written) * 2);
        DecodedArgument item = decode_argument<1>(line, cursor, index == 0, output);
        unsafe_position<ArgumentRange>(
            unsafe_address(address_bits(ranges) + usize(index) * size_of<ArgumentRange>())
        ) = ArgumentRange(written, item.length);
        written += item.length;
        cursor = command_line_skip_space(line, item.next);
    }
}

address argument_at(address head,u64 offset) on cpu {
    return unsafe_address(address_bits(head)+offset);
}

CommandArgument encode_argument(CommandLineSpan input,address output) on cpu {
    u32 index=0;
    u64 written=0u64;
    u64 text=1u64;
    while (index<input.length) {
        u32 value=u32(command_line_at(input,index));
        index+=1;
        if (value>=0xd800 && value<=0xdbff && index<input.length) {
            let next=u32(command_line_at(input,index));
            if (next>=0xdc00 && next<=0xdfff) {
                value=0x10000+((value-0xd800)<<10)+(next-0xdc00);
                index+=1;
            }
        }
        if (value>=0xd800 && value<=0xdfff) { text=0u64; }
        let encoded=blink.unicode_scalar::utf8_units(value);
        for (byte in 0..encoded.length) {
            unsafe_position<u8>(argument_at(output,written))=u8(encoded.bits>>(byte*8));
            written+=1u64;
        }
    }
    return CommandArgument(output,written,text);
}

extern "C" NativeArguments read_tool_arguments() on cpu {
    CommandLineSpan line=blink_process_command_line();
    let executable=decode_argument<0>(line,0,true,address());
    u32 cursor=command_line_skip_space(line,executable.next);
    if (cursor==line.length) { return NativeArguments(address(),address(),0u64); }

    // Every argument consumes a command line unit and adjacent arguments have a separator.
    u64 units=u64(line.length-cursor);
    u64 capacity=(units+1u64)/2u64;
    u64 row_bytes=capacity*size_of<CommandArgument>();
    u64 span_bytes=capacity*size_of<CommandLineSpan>();
    // Separators make room for each native terminator except the final one.
    u64 wide_bytes=(units+1u64)*2u64;
    address arguments=HeapAlloc(GetProcessHeap(),0,row_bytes+span_bytes+wide_bytes+units*3u64);
    if (arguments==address()) { abort(); }
    address spans=argument_at(arguments,row_bytes);
    address wide=argument_at(spans,span_bytes);
    address bytes=argument_at(wide,wide_bytes);
    u64 count=0u64;
    while (cursor<line.length) {
        let item=decode_argument<1>(line,cursor,false,wide);
        let span=CommandLineSpan(wide,item.length);
        let argument=encode_argument(span,bytes);
        unsafe_position<CommandLineSpan>(argument_at(spans,count*size_of<CommandLineSpan>()))=span;
        unsafe_position<CommandArgument>(argument_at(arguments,count*size_of<CommandArgument>()))=argument;
        let end=argument_at(wide,u64(item.length)*2u64);
        unsafe_position<u16>(end)=u16(0);
        wide=argument_at(end,2u64);
        bytes=argument_at(bytes,argument.length);
        count+=1u64;
        cursor=command_line_skip_space(line,item.next);
    }
    return NativeArguments(arguments,spans,count);
}

extern "C" void release_tool_arguments(NativeArguments arguments) on cpu {
    if (arguments.rows!=address()) { HeapFree(GetProcessHeap(),0,arguments.rows); }
}

