module bootstrap.linker_plugin_entry;
import blink.windows.error;

extern "C" handle LoadLibraryExW(address path,address reserved,u32 flags) on cpu from "KERNEL32.dll";
extern "C" address GetProcAddress(handle library,address symbol) on cpu from "KERNEL32.dll";
extern "C" i32 FreeLibrary(handle library) on cpu from "KERNEL32.dll";

const u32 LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR=0x00000100;
const u32 LOAD_LIBRARY_SEARCH_DEFAULT_DIRS=0x00001000;

LinkerEntryResult invoke_linker_plugin(address image) on cpu {
    let library=LoadLibraryExW(image,address(),LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR|LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (library==handle()) { return LinkerEntryResult(LinkerEntryPhase::Load,GetLastError()); }

    let name="blink_linker_run\0";
    let entry=GetProcAddress(library,address_of(name[0]));
    if (entry==address()) {
        let error=GetLastError();
        FreeLibrary(library);
        return LinkerEntryResult(LinkerEntryPhase::FindEntry,error);
    }

    let run=unsafe_function<cfn<u32>>(entry);
    let exit=run();
    if (FreeLibrary(library)==0) { return LinkerEntryResult(LinkerEntryPhase::Unload,GetLastError()); }
    return LinkerEntryResult(LinkerEntryPhase::Exited,exit);
}
