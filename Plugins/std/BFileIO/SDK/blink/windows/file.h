module blink.windows.file;
import blink.sequence;
import blink.unicode;
import blink.windows.file_native;

enum ReadError : u32 {
    System(u32) = 1;
    Sequence(SequenceError) = 2;
};
struct CloseError { handle handle; u32 code; };
struct ReadCloseError { ReadError read; CloseError close; };
enum SourceError : u32 {
    Open(u32) = 1;
    Read(ReadError) = 2;
    Close(CloseError) = 3;
    ReadAndClose(ReadCloseError) = 4;
    Decode(DecodeError) = 5;
};

result<dataset<u8>,SourceError> read_binary(address path) on cpu;
result<dataset<u8>,SourceError> read_utf8(address path) on cpu;
struct WriteSystemError { u32 completed; u32 code; };
enum WriteError : u32 {
    System(WriteSystemError) = 1;
    NoProgress(u32) = 2;
};
struct WriteCloseError { WriteError write; CloseError close; };
enum OutputError : u32 {
    Open(u32) = 1;
    Write(WriteError) = 2;
    Close(CloseError) = 3;
    WriteAndClose(WriteCloseError) = 4;
};

result<u32,WriteError> write_bytes(handle file,read dataset<u8> data) on cpu;
result<u32,OutputError> write_binary(address path,read dataset<u8> data) on cpu;
result<u32,OutputError> create_new_binary(address path,read dataset<u8> data) on cpu;

struct FileApplyCloseError { u32 code; CloseError close; };
enum FileChangeError : u32 {
    Open(u32) = 1;
    Apply(u32) = 2;
    Close(CloseError) = 3;
    ApplyAndClose(FileApplyCloseError) = 4;
};
enum RenameError : u32 {
    LengthOverflow = 1;
    Change(FileChangeError) = 2;
    Nul(u32) = 3;
};
result<void,RenameError> rename(address source,read dataset<u16> target) on cpu;
result<void,FileChangeError> remove_file(address path) on cpu;
