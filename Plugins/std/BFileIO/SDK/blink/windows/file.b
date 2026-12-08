module blink.windows.file;
import blink.windows.system;
import blink.windows.error;
import blink.windows.memory;
import blink.windows.path_core;

const u32 ERROR_NOT_ENOUGH_MEMORY = 8;

result<dataset<u8>,ReadError> read_bytes(handle file) on cpu {
    dataset<u8> data=dataset<u8>(0);
    dataset<u8> buffer=dataset<u8>(65536);
    while (true) {
        u32 received=0;
        i32 status=ReadFile(file,address_of(buffer[0]),buffer.length,received,address());
        if (status == 0) { return Err(ReadError::System(GetLastError())); }
        if (received == 0) { return Ok(data); }
        let chunk=resize(buffer,received,u8(0));
        match (extend(data,chunk)) {
            Ok(next) { data=next; }
            Err(failure) { return Err(ReadError::Sequence(failure.reason)); }
        }
        buffer=resize(chunk,65536,u8(0));
    }
}

result<dataset<u8>,SourceError> read_binary(address path) on cpu {
    handle file=CreateFileW(path,2147483648,7,address(),3,128,handle());
    if (file == INVALID_HANDLE_VALUE) {
        return Err(SourceError::Open(GetLastError()));
    }
    result<dataset<u8>,ReadError> contents=read_bytes(file);
    i32 closed=CloseHandle(file);
    u32 close_error=0;
    if (closed == 0) { close_error=GetLastError(); }
    match (contents) {
        Ok(data) {
            if (closed == 0) { return Err(SourceError::Close(CloseError(file,close_error))); }
            return Ok(data);
        }
        Err(error) {
            if (closed == 0) {
                return Err(SourceError::ReadAndClose(ReadCloseError(error,CloseError(file,close_error))));
            }
            return Err(SourceError::Read(error));
        }
    }
}
result<dataset<u8>,SourceError> read_utf8(address path) on cpu {
    match (read_binary(path)) {
        Ok(data) {
            match (scalar_length_utf8(data)) {
                Ok(count) { return Ok(data); }
                Err(error) { return Err(SourceError::Decode(error)); }
            }
        }
        Err(error) { return Err(error); }
    }
}

result<u32,WriteError> write_bytes(handle file,read dataset<u8> data) on cpu {
    u32 completed=0;
    while (completed<data.length) {
        u32 written=0;
        i32 status=WriteFile(file,address_of(data[completed]),data.length-completed,
            written,address());
        if (status == 0) {
            return Err(WriteError::System(WriteSystemError(completed,GetLastError())));
        }
        if (written == 0) { return Err(WriteError::NoProgress(completed)); }
        completed+=written;
    }
    return Ok(completed);
}

result<u32,OutputError> write_file(address path,read dataset<u8> data,u32 creation) on cpu {
    handle file=CreateFileW(path,1073741824,7,address(),creation,128,handle());
    if (file == INVALID_HANDLE_VALUE) {
        return Err(OutputError::Open(GetLastError()));
    }
    result<u32,WriteError> outcome=write_bytes(file,data);
    i32 closed=CloseHandle(file);
    u32 close_error=0;
    if (closed == 0) { close_error=GetLastError(); }
    match (outcome) {
        Ok(completed) {
            if (closed == 0) { return Err(OutputError::Close(CloseError(file,close_error))); }
            return Ok(completed);
        }
        Err(error) {
            if (closed == 0) {
                return Err(OutputError::WriteAndClose(WriteCloseError(error,CloseError(file,close_error))));
            }
            return Err(OutputError::Write(error));
        }
    }
}

result<u32,OutputError> write_binary(address path,read dataset<u8> data) on cpu {
    return write_file(path,data,2);
}

result<u32,OutputError> create_new_binary(address path,read dataset<u8> data) on cpu {
    return write_file(path,data,1);
}

result<void,FileChangeError> change_file(address path,i32 information_class,
    address information,u32 bytes,u32 flags) on cpu {
    handle file=CreateFileW(path,65536,7,address(),3,flags,handle());
    if (file == INVALID_HANDLE_VALUE) {
        return Err(FileChangeError::Open(GetLastError()));
    }
    i32 applied=SetFileInformationByHandle(file,information_class,information,bytes);
    u32 apply_error=0;
    if (applied == 0) { apply_error=GetLastError(); }
    i32 closed=CloseHandle(file);
    u32 close_error=0;
    if (closed == 0) { close_error=GetLastError(); }
    if (applied == 0) {
        if (closed == 0) {
            return Err(FileChangeError::ApplyAndClose(FileApplyCloseError(
                apply_error,CloseError(file,close_error))));
        }
        return Err(FileChangeError::Apply(apply_error));
    }
    if (closed == 0) { return Err(FileChangeError::Close(CloseError(file,close_error))); }
    return Ok();
}

result<void,RenameError> rename(address source,read dataset<u16> target) on cpu {
    address data=address();
    if (target.length!=0) { data=address_of(target[0]); }
    match (rename_information(UnitSpan(data,u64(target.length)),true)) {
        Ok(information) {
            result<void,FileChangeError> outcome=change_file(source,i32(22),information.data,information.bytes,35651584);
            HeapFree(GetProcessHeap(),0,information.data);
            match (outcome) {
                Ok() { return Ok(); }
                Err(error) { return Err(RenameError::Change(error)); }
            }
        }
        Err(error) {
            match (error) {
                LengthOverflow() { return Err(RenameError::LengthOverflow()); }
                Allocation() { return Err(RenameError::Change(FileChangeError::Apply(ERROR_NOT_ENOUGH_MEMORY))); }
                Nul(index) { return Err(RenameError::Nul(index)); }
            }
        }
    }
}

struct DispositionInfo { u32 flags; };

result<void,FileChangeError> remove_file(address path) on cpu {
    DispositionInfo info=DispositionInfo(19);
    return change_file(path,i32(21),address_of(info),u32(size_of<DispositionInfo>()),2097152);
}
