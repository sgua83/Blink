# Native plugins

Blink plugins are organized around independently usable functions with their own public interfaces and release artifacts. A package can carry a CPU DLL and a Vulkan BLL for the same function. The compiler writes relocatable objects or GPU intermediate objects. The linker uses compiled inputs to produce archives, DLLs, BLLs and executables.

| Package | Purpose | Source availability | Current status |
|---|---|---|---|
| [BLinker](BLinker/plugin.blplugin) | Links compiled objects and builds native archives | Open source | Windows x64 |
| [BConditionEval](compiler/BConditionEval/plugin.blplugin) | Evaluates conditions during compilation on authorized GPU devices | Open source | Vulkan |
| [BRuntime](runtime/BRuntime/plugin.blplugin) | Provides the execution runtime and Windows system library inputs for native linking | Open source | Windows x64 |
| [BDomainBuild](domain/BDomainBuild/README.md) | Distributed builds and compiled artifact delivery | Closed source | Planned |
| [BDomainCompute](domain/BDomainCompute/README.md) | Distributed native execution | Closed source | Planned |


Plugin names start with `B`. The declaration, installation directory, and dependency references use the same name.

## Native formats and loading

| Package | Purpose |
|---|---|
| [BCoff](native/BCoff/plugin.blplugin) | Reads Windows x64 COFF sections, symbols and relocations, and applies supported relocations |
| [BNativeImage](native/BNativeImage/plugin.blplugin) | Maps Windows x64 code, relocates it, manages unwind tables and native-library references, and releases loaded images |
| [BNativeDebug](native/BNativeDebug/plugin.blplugin) | Windows debug events, thread context snapshots, and native stack walking |
| [BNativeError](native/BNativeError/plugin.blplugin) | Owns native execution error messages and records which resource positions were consumed |
| [BTypeInfo](native/BTypeInfo/plugin.blplugin) | Built-in type identity and layout information for native consumers |
| [BParallel](native/BParallel/plugin.blplugin) | Native sorting, reduction, scan, compaction, and GPU scan roles |
| [BWire](native/BWire/plugin.blplugin) | Shared binary fields and device capability records |
| [BExecutionImage](native/BExecutionImage/plugin.blplugin) | Reads and writes execution plans and CPU or GPU images |
| [BIR](native/BIR/plugin.blplugin) | IR traversal and inspection queries |
| [BTypeLayout](native/BTypeLayout/plugin.blplugin) | Value and texture layouts and scalar range queries |
| [BAssetCodec](native/BAssetCodec/plugin.blplugin) | BLDATA and BLTEX encoding and decoding |
| [BValueCodec](native/BValueCodec/plugin.blplugin) | Value, address layout and condition record encoding |
| [BPlugin](native/BPlugin/plugin.blplugin) | Reads installed package manifests and resolves declared dependencies, native archives and Vulkan libraries |
| [BHostTools](native/BHostTools/plugin.blplugin) | Locates installed SDKs and native tools, invokes them and reads their output |
| [BNames](native/BNames/plugin.blplugin) | Stores, orders and encodes language symbol names |

BCoff provides a B interface and a Windows x64 module archive. It reads bytes owned by the caller. Programs import the package while compiling and pass its manifest to `blink` with their compiled objects.

## Vulkan plugins

| Package | Purpose | Direct package dependencies |
|---|---|---|
| [BVulkanDevice](gpu/BVulkanDevice/plugin.blplugin) | Vulkan instance, physical device and capability discovery, compute queues, and logical device lifecycle | BMemory |
| [BVulkanMemory](gpu/BVulkanMemory/plugin.blplugin) | Vulkan buffer and image storage, mapping, views, and samplers | BMemory |
| [BVulkanPipeline](gpu/BVulkanPipeline/plugin.blplugin) | Vulkan pipeline layouts, shader stages, and descriptor writes | BMemory |
| [BVulkanSubmission](gpu/BVulkanSubmission/plugin.blplugin) | Vulkan command recording, submission dependencies, fences, and timestamps | BMemory, BVulkanPipeline |

Each Vulkan package ships B headers, a B module archive and a native host archive assembled from the same compiled modules. BRuntime consumes the host archives through its package manifest.

A module source entry can declare its intermediate object filename with `object`. Release assembly builds the selected package set in manifest dependency order. It passes named objects from the compiler's intermediate output directory into their owning packages' archives and removes those members from BRuntime. BFileIO supplies native path operations and the file streams used by asset loading and writing and BText supplies the text operations used by diagnostic and JSON output. The Windows BVector DLL links against the assembled BRuntime package. A standalone package build compiles the declared B sources before assembling its archives. Each source input and installed header can declare its source root within the build snapshot. Entries without their own root use the package source root. Library modules use the shared library tree by default. BParallel consumes BTypeInfo's type identities and layouts alongside the ordinary work, time, and memory packages. BWire encodes the shared binary fields and device capability records used by compiler contracts and the runtime. BExecutionImage uses BWire to encode and decode the plan and code records of the same CPU or GPU execution image. BAssetCodec uses BFileIO for file ownership, BWire for byte ranges and BTypeLayout for mip extents. BText provides shared numeric text parsing. BValueCodec owns value and condition records and uses BWire and BTypeInfo. BParallel supplies GPU scan shader roles through the BIR interface.

## Standard library

The Blink standard library consists of the standard packages in `Plugins/std/`. Each package includes its public B header in `SDK/`. Pass a package manifest to `bc --import` for compilation and to `blink` for linking. Both tools read the required Windows x64 module archives through the declared package dependencies.

```powershell
bc -c app.b --import "$blink/Plugins/std/BFileIO/plugin.blplugin" -o app.obj
blink app.obj "$blink/Plugins/std/BFileIO/plugin.blplugin" -o app.exe
```

| Package | Purpose | Direct package dependencies |
|---|---|---|
| [BMap](std/BMap/plugin.blplugin) | An associative map of u64 keys and ordinary copyable values, and the native ordered tree | |
| [BVector](std/BVector/plugin.blplugin) | Three-dimensional f32 dot and cross products and batched dot products on CPU and Vulkan | |
| [BMemory](std/BMemory/plugin.blplugin) | Native heap and page operations, overlapping byte moves, and growable native row storage | |
| [BSequence](std/BSequence/plugin.blplugin) | Generic dataset sequence operations and the instances used by other standard packages | |
| [BText](std/BText/plugin.blplugin) | Integer and hexadecimal formatting | |
| [BUnicode](std/BUnicode/plugin.blplugin) | Unicode encoding, decoding and conversion | BSequence |
| [BFileIO](std/BFileIO/plugin.blplugin) | Windows file, path, directory and host file byte operations | BMemory, BSequence, BSystem, BTime, BUnicode |
| [BTime](std/BTime/plugin.blplugin) | Windows high-resolution intervals, file timestamps, and thread and process CPU time | |
| [BProcess](std/BProcess/plugin.blplugin) | Windows command lines, process environments, child processes, and jobs | BMemory, BUnicode |
| [BWork](std/BWork/plugin.blplugin) | Windows thread-pool work, task completion, and parallel range execution | BMemory, BTime |
| [BSystem](std/BSystem/plugin.blplugin) | Windows handles, threads, synchronization, error status, and system information | |

The map ships u32 instances and its generic source. Its entry storage uses a linear key search, with deletion filling the slot from the tail. Additional sequence instances compile from `BSequence/SDK/blink/sequence.b`. Code that uses an installed concrete instance can import the compiled module archive. Plugin manifests use UTF-8 without BOM. The actual package name is also its dependency name. Standard packages own their source inputs and generic instances in the artifact entries of their manifests. Windows CPU libraries use `Binaries/windows-x64/` and Vulkan GPU libraries use `Binaries/vulkan/`.

BVector ships the B module archive for B callers, `VectorDot.dll` with its generated C header and import library for native hosts, and `VectorDot.bll` for Vulkan. The DLL and BLL use the same `blink.vector::dot3_many` implementation. Native hosts use the DLL's `VectorDot_create`, `VectorDot_run` and `VectorDot_destroy` entry points. Vulkan callers select the qualified B entry through the package manifest.

## Domain plugins

The `Plugins/domain/` directories hold public documentation and released domain plugin binaries. The host programs and machine maintenance services follow their own deployment lifecycle. Platform artifacts use `Binaries/<os>-<architecture>`. Distribution terms accompany each released closed package. Windows x64 is the current base toolchain target. Domain plugin binaries have not been released.

| Target directory | Native artifacts | Support |
|---|---|---|
| windows-x64 | .dll libraries and .exe programs | Domain packages pending implementation |
| windows-arm64 | Windows ARM64 libraries and programs | Planned |
| linux-x64 | .so libraries and native programs | Planned |
| linux-arm64 | .so libraries and native programs | Planned |
| android-arm64 | .so libraries with the supported application package | Planned |

A plugin is bound through its versioned native interface when loaded. Existing work retains its code and resources until its CPU, GPU, communication and callback consumers finish. A new version receives new work according to its supported interface and state contract.
