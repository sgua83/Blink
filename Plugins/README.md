# Native plugins

Blink plugins are organized around independently usable functions with their own public interfaces and release artifacts. A package can carry a CPU DLL and a Vulkan BLL for the same function. The compiler writes relocatable objects or GPU intermediate objects. The linker uses compiled inputs to produce archives, DLLs, BLLs and executables.

| Package | Purpose | Source availability | Current status |
|---|---|---|---|
| [BLinker](BLinker/plugin.blplugin) | Selects compiled inputs, binds entry contracts, and assembles native archives, executables, DLLs, and CPU or GPU execution images | Open source | Windows x64 |
| [BConditionEval](compiler/BConditionEval/plugin.blplugin) | Interprets required condition inputs and evaluates device rounds on authorized GPUs | Open source | Windows x64 and Vulkan |
| [BRuntime](runtime/BRuntime/plugin.blplugin) | Provides the execution runtime and Windows system library inputs for native linking | Open source | Windows x64 |
| [BDomainBuild](domain/BDomainBuild/README.md) | Distributed builds and compiled artifact delivery | Closed source | Planned |
| [BDomainCompute](domain/BDomainCompute/README.md) | Distributed native execution | Closed source | Planned |


Plugin names start with `B`. The manifest, installation directory, and dependency references use the same name. Data structures that use a Blink language prefix use `B`, including declarations shared with native hosts.

## Native support plugins

| Package | Purpose |
|---|---|
| [BCoff](native/BCoff/plugin.blplugin) | Reads Windows x64 COFF sections, symbols and relocations, applies supported relocations, and reads and writes native COFF archives |
| [BObject](native/BObject/plugin.blplugin) | Reads and writes Blink compiled-object metadata, native symbol bindings, sections and relocations, and assembles native import and host archives |
| [BLinkImage](native/BLinkImage/plugin.blplugin) | Lays out selected native code sections and writes Windows x64 PE images |
| [BNativeImage](native/BNativeImage/plugin.blplugin) | Maps Windows x64 code, relocates it, manages unwind tables and native-library references, and releases loaded images |
| [BNativeDebug](native/BNativeDebug/plugin.blplugin) | Windows debug events, thread contexts, stack walking and static stack reports |
| [BCodeObservation](native/BCodeObservation/plugin.blplugin) | Records and queries native code ranges, ABI facts and saved source origins from original COFF objects and execution images |
| [BNativeError](native/BNativeError/plugin.blplugin) | Owns native execution error messages and records which resource positions were consumed |
| [BTypeInfo](native/BTypeInfo/plugin.blplugin) | Built-in type identity and layout information for native consumers |
| [BParallel](native/BParallel/plugin.blplugin) | Native sorting, reduction, scan, compaction, and GPU scan roles |
| [BWire](native/BWire/plugin.blplugin) | Shared binary fields and device capability records |
| [BExecutionImage](native/BExecutionImage/plugin.blplugin) | Reads and writes execution plans and CPU or GPU images |
| [BArtifact](native/BArtifact/plugin.blplugin) | Program and stage reports, artifact encoding, byte buffers, and native publication of compiled outputs |
| [BIR](native/BIR/plugin.blplugin) | IR traversal and inspection queries |
| [BIRAnalysis](native/BIRAnalysis/plugin.blplugin) | Analyzes IR control flow, data flow, effect and alias relations, resource references, and private slots |
| [BIRTransform](native/BIRTransform/plugin.blplugin) | Rewrites shared IR and applies reductions, tile transformations, and fusion |
| [BX64Emit](native/BX64Emit/plugin.blplugin) | Produces x64 code, calling frames, registers and unwind records using shared IR |
| [BNativeObject](native/BNativeObject/plugin.blplugin) | Encodes application, algorithm and resource entry records into relocatable native objects |
| [BTypeLayout](native/BTypeLayout/plugin.blplugin) | Value, field and texture layouts using BScalar range queries |
| [BAssetCodec](native/BAssetCodec/plugin.blplugin) | BLDATA and BLTEX encoding and decoding |
| [BValueCodec](native/BValueCodec/plugin.blplugin) | Value, address layout and condition record encoding |
| [BProof](native/BProof/plugin.blplugin) | Proof facts, numeric and length relations, predicate projection, and public contract encoding |
| [BBorrow](native/BBorrow/plugin.blplugin) | Borrow relationships, graph traversal and memory-history replay |
| [BPlugin](native/BPlugin/plugin.blplugin) | Reads installed package manifests and resolves declared dependencies, native archives and Vulkan libraries |
| [BHostTools](native/BHostTools/plugin.blplugin) | Holds the installed Blink SDK and runs host processes with captured output |
| [BTargetParticipation](native/BTargetParticipation/plugin.blplugin) | Execution-target requirements and participation for functions and algorithms |
| [BOutputContract](native/BOutputContract/plugin.blplugin) | Function output contracts, initialization, return paths, and published result models |
| [BProofCapture](native/BProofCapture/plugin.blplugin) | Source proof capture, branch refinement, prefix facts, and output aliases |
| [BWriteAnalysis](native/BWriteAnalysis/plugin.blplugin) | Source write effects, loop ranges, and IR storage overlap analysis |
| [BViewAnalysis](native/BViewAnalysis/plugin.blplugin) | Borrowed-view liveness, use points, and call-reader topology |
| [BTypeRules](native/BTypeRules/plugin.blplugin) | Type families, references, value formation, and operator rules |
| [BCallContract](native/BCallContract/plugin.blplugin) | Call argument binding, native function signatures, and input and access contracts |
| [BTaskContract](native/BTaskContract/plugin.blplugin) | Task launch bindings, parameter and completion layouts, and return sources |
| [BOwnership](native/BOwnership/plugin.blplugin) | Value ownership, storage paths, moves, initialization, and release planning |
| [BBuildInputs](native/BBuildInputs/plugin.blplugin) | Build input capture, dependency identity, and reuse decisions |
| [BConstantEval](native/BConstantEval/plugin.blplugin) | Compile-time constant evaluation, dependency cycles, and value checks |
| [BGenerics](native/BGenerics/plugin.blplugin) | Generic argument bindings, static-use checking, instance keys, and specialization |
| [BModuleInterface](native/BModuleInterface/plugin.blplugin) | Module declaration catalogs, signature contracts, and source import resolution |
| [BBuildGraph](native/BBuildGraph/plugin.blplugin) | Build dependency graphs, ready work, jobserver permits, and compiler worker leases |
| [BNames](native/BNames/plugin.blplugin) | Stores, orders and encodes language symbol names |
| [BSyntax](native/BSyntax/plugin.blplugin) | Reads Blink source and numeric literals, returns syntax trees, and owns syntax storage |

BCoff provides a B interface and a Windows x64 module archive. It reads bytes owned by the caller. Programs import the package while compiling and pass its manifest to `blink` with their compiled objects.

## GPU plugins

[BSpirvEmit](gpu/BSpirvEmit/plugin.blplugin) derives device requirements and emits SPIR-V shaders from the shared IR. Its host archive provides the shader compiler. The compiler emits device objects and the linker assembles the Vulkan libraries.

| Package | Purpose | Direct package dependencies |
|---|---|---|
| [BSpirv](gpu/BSpirv/plugin.blplugin) | SPIR-V binary reading and structured shader inspection | BArtifact, BFileIO, BObject, BParallel |

### Vulkan runtime plugins

| Package | Purpose | Direct package dependencies |
|---|---|---|
| [BVulkanDevice](gpu/BVulkanDevice/plugin.blplugin) | Vulkan instance, physical device and capability discovery, compute queues, and logical device lifecycle | BMemory |
| [BVulkanMemory](gpu/BVulkanMemory/plugin.blplugin) | Vulkan buffer and image storage, mapping, views, and samplers | BMemory |
| [BVulkanAcceleration](gpu/BVulkanAcceleration/plugin.blplugin) | Vulkan acceleration structure creation, build and refit recording, and instance encoding | — |
| [BVulkanPipeline](gpu/BVulkanPipeline/plugin.blplugin) | Vulkan pipeline layouts, shader stages, and descriptor writes | BMemory |
| [BVulkanSubmission](gpu/BVulkanSubmission/plugin.blplugin) | Vulkan command recording, submission dependencies, fences, and timestamps | BMemory, BVulkanPipeline |
| [BVulkanPresentation](gpu/BVulkanPresentation/plugin.blplugin) | Win32 surface and swapchain lifecycle, image acquisition, and Vulkan window presentation | — |

Each Vulkan package ships B headers, a B module archive and a native host archive assembled from the same compiled modules. BRuntime consumes the host archives through its package manifest.

Release assembly builds packages in manifest dependency order. Each manifest assigns intermediate objects and installed headers to its package. The launcher and installer compile against their package manifests and link with the matching host archives. BLinker ships its DLL, B interfaces, module archive and host archive in one package. The package builder links the DLL from the selected functional host archives and the linker's native host inputs before publishing the manifest. Packages shared by the launcher, linker and installer are assembled once for the same SDK.

## Standard library

The Blink standard library consists of the standard packages in `Plugins/std/`. Each package includes its public B headers and declares any public B sources it ships in `SDK/`. Pass a package manifest to `bc --import` for compilation and to `blink` for linking. The compiler reads the declared interfaces and compiled contracts. The linker selects native members from the declared module archives.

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
| [BScalar](std/BScalar/plugin.blplugin) | Scalar arithmetic and conversion, interval sets, and bit-range queries | BTypeInfo |
| [BHash](std/BHash/plugin.blplugin) | SHA-256 over byte ranges and streams | BText |
| [BUnicode](std/BUnicode/plugin.blplugin) | Unicode encoding, decoding and conversion | BSequence |
| [BFileSystem](std/BFileSystem/plugin.blplugin) | Windows paths, directory creation and enumeration, and file metadata | BMemory, BSystem, BTime |
| [BFileIO](std/BFileIO/plugin.blplugin) | File and asset streams, including UTF-8 file input | BFileSystem, BMemory, BSequence, BSystem, BUnicode |
| [BTime](std/BTime/plugin.blplugin) | Windows high-resolution intervals, file timestamps, and thread and process CPU time | BSystem |
| [BProcess](std/BProcess/plugin.blplugin) | Windows command lines, argument decoding and matching, process environments, child processes, and jobs | BMemory, BSystem, BUnicode |
| [BWork](std/BWork/plugin.blplugin) | Windows thread-pool work, task completion, and parallel range execution | BMemory, BTime |
| [BSystem](std/BSystem/plugin.blplugin) | Windows handles, threads, synchronization, error status, and system information | |

The map ships u32 instances and its generic source. Its entry storage uses a linear key search, with deletion filling the slot from the tail. BSequence supplies its generic implementation and interface in `BSequence/SDK/blink/`. Additional instances compile from that source. BUnicode owns its text conversion implementation and interface in `BUnicode/SDK/blink/` and imports the sequence instances from BSequence. Code that uses an installed concrete instance can import the compiled module archive. Plugin manifests use UTF-8 without BOM. The actual package name is also its dependency name. Standard packages own their source inputs and generic instances in the artifact entries of their manifests. Windows CPU libraries use `Binaries/windows-x64/` and Vulkan GPU libraries use `Binaries/vulkan/`.

BVector ships a module archive for B callers, `VectorDot.dll` with its C header and import library, and `VectorDot.bll` for Vulkan. Both binaries use `blink.vector::dot3_batch`. A `BVectorDot` record holds two input vectors and the dot product written for that pair. Native callers use `VectorDot_create`, `VectorDot_run` and `VectorDot_destroy`. Vulkan callers select blink.vector::dot3_batch through the package manifest.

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
