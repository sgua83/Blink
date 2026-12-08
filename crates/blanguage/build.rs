#[path = "src/build/bootstrap_jobs.rs"]
mod bootstrap_jobs;
#[path = "src/build/compiler_identity.rs"]
mod compiler_identity;

use bootstrap_jobs::{Archive, Job};
use std::{
    env,
    fs, io,
    path::{Path, PathBuf},
};

fn compile(name: &'static str, source: &str, include: &str, output: PathBuf) -> Job {
    Job {
        name,
        source: source.into(),
        root: include.into(),
        output,
        inputs: Vec::new(),
        instances: &[],
    }
}

fn native_modules(out: &Path, linker: bool, compiler: bool) -> Result<(), Box<dyn std::error::Error>> {
    use std::{fs::OpenOptions, os::windows::fs::OpenOptionsExt};
    // Cargo already owns one job for this build script and exposes the remaining budget.
    let cargo = unsafe { jobserver::Client::from_env() }
        .ok_or_else(|| io::Error::other("缺少Cargo的B引导构建工作许可"))?;
    println!("cargo:rerun-if-env-changed=BLINK_BOOTSTRAP_SDK");
    let seed = match env::var_os("BLINK_BOOTSTRAP_SDK") {
        Some(path) => PathBuf::from(path),
        None => {
            println!("cargo:rerun-if-env-changed=ProgramFiles");
            PathBuf::from(env::var_os("ProgramFiles").ok_or("缺少ProgramFiles")?).join("Blink")
        }
    };
    // The inputs stay installed until their final compiler and archiver have exited.
    let _seed_use = OpenOptions::new()
        .read(true)
        .share_mode(1)
        .open(seed.join("VERSION"))?;
    for name in ["VERSION", "bin/bc.exe", "bin/blink.exe"] {
        println!("cargo:rerun-if-changed={}", seed.join(name).display());
    }
    let value_archive = out.join("blink_value_format.lib");
    let target_archive = out.join("blink_compiled_targets.lib");
    let compiler_archive = out.join("blink_compiler_bootstrap.lib");
    let object = |name: &str| out.join(format!("blink_compiler_{name}.obj"));
    let coff_source = "library/blink/windows/coff";
    for extension in ["b", "h"] {
        println!("cargo:rerun-if-changed=src/codec/value_format.{extension}");
        println!("cargo:rerun-if-changed=src/codec/layout.{extension}");
        println!("cargo:rerun-if-changed=../../{coff_source}.{extension}");
    }
    let mut jobs = vec![
        compile(
            "value_format",
            "src/codec/value_format.b",
            "src",
            out.join("blink_value_format.obj"),
        ),
        compile(
            "coff_read",
            &format!("../../{coff_source}.b"),
            "../../library",
            object("coff_read"),
        ),
        compile(
            "layout",
            "src/codec/layout.b",
            "src",
            object("layout"),
        ),
    ];
    for (name, module) in [
        ("builtin_type", "codec/builtin_type"),
        ("value_wire", "codec/value_wire"),
        ("resource_plan", "codec/resource_plan"),
        ("resource_image", "codec/resource_image"),
        ("number_text", "codec/number_text"),
        ("ir_inspection", "codec/ir_inspection"),
        ("shared_type_layout", "codec/type_layout"),
        ("shared_ir_dataflow", "codec/ir_dataflow"),
        ("condition_tree", "codec/condition_tree"),
        ("scalar_ranges", "codec/scalar_ranges"),
        ("scan_roles", "spirv/scan_roles"),
    ] {
        for extension in ["b", "h"] {
            println!("cargo:rerun-if-changed=src/{module}.{extension}");
        }
        jobs.push(compile(name, &format!("src/{module}.b"), "src", object(name)));
    }
    let value_format_job = jobs.iter().position(|job| job.name == "value_format").unwrap();
    let shared_type_layout_job = jobs.iter().position(|job| job.name == "shared_type_layout").unwrap();
    let value_wire_job = jobs.iter().position(|job| job.name == "value_wire").unwrap();
    let ir_dataflow_job = jobs.iter().position(|job| job.name == "shared_ir_dataflow").unwrap();
    jobs.iter_mut().find(|job| job.name == "ir_inspection").unwrap().inputs.push(ir_dataflow_job);
    jobs[value_format_job].inputs.push(value_wire_job);
    for job in &mut jobs {
        if matches!(job.name, "resource_plan" | "resource_image") {
            job.inputs.push(value_wire_job);
        }
    }
    for (name, source) in [
        ("native_rows", "library/blink/windows/native_rows"),
        ("cpu_image", "library/blink/windows/cpu_image"),
        ("gpu_dependencies", "library/blink/windows/gpu_dependencies"),
        ("cpu_sort", "library/blink/windows/cpu_sort"),
        ("cpu_work", "library/blink/windows/work"),
        ("native_error", "library/blink/windows/native_error"),
        ("cpu_time", "library/blink/windows/time"),
        ("vulkan_query", "library/blink/windows/vulkan_query"),
        ("vulkan_fence", "library/blink/windows/vulkan_fence"),
        ("vulkan_commands", "library/blink/windows/vulkan_commands"),
        ("vulkan_buffers", "library/blink/windows/vulkan_buffers"),
        ("vulkan_descriptors", "library/blink/windows/vulkan_descriptors"),
        ("vulkan_pipelines", "library/blink/windows/vulkan_pipelines"),
        ("vulkan_images", "library/blink/windows/vulkan_images"),
        ("vulkan_ray", "library/blink/windows/vulkan_ray"),
        ("vulkan_present", "library/blink/windows/vulkan_present"),
        ("vulkan_instances", "library/blink/windows/vulkan_instances"),
        ("vulkan_device_admission", "library/blink/windows/vulkan_device_admission"),
        ("vulkan_logical_devices", "library/blink/windows/vulkan_logical_devices"),
        ("vulkan_device_start", "library/blink/windows/vulkan_device_start"),
        ("path_core", "library/blink/windows/path_core"),
        ("text_core", "library/blink/text_core"),
    ] {
        for extension in ["b", "h"] {
            println!("cargo:rerun-if-changed=../../{source}.{extension}");
        }
        jobs.push(compile(name, &format!("../../{source}.b"), "../../library", object(name)));
    }
    let admission = jobs.iter().position(|job| job.name == "vulkan_device_admission").unwrap();
    let native_rows = jobs.iter().position(|job| job.name == "native_rows").unwrap();
    jobs.iter_mut().find(|job| job.name == "vulkan_logical_devices").unwrap().inputs.extend([admission, native_rows]);
    let logical_devices = jobs.iter().position(|job| job.name == "vulkan_logical_devices").unwrap();
    jobs.iter_mut().find(|job| job.name == "vulkan_device_start").unwrap().inputs.extend([admission, logical_devices]);
    let cpu_time = jobs.iter().position(|job| job.name == "cpu_time").unwrap();
    jobs.iter_mut().find(|job| job.name == "cpu_work").unwrap().inputs.push(cpu_time);
    let cpu_work = jobs.iter().position(|job| job.name == "cpu_work").unwrap();
    jobs.iter_mut().find(|job| job.name == "cpu_sort").unwrap().inputs.push(cpu_work);
    for job in &mut jobs {
        if matches!(job.name, "cpu_image" | "gpu_dependencies" | "vulkan_buffers" | "vulkan_descriptors" | "vulkan_pipelines") {
            job.inputs.push(native_rows);
        }
    }
    for extension in ["b", "h"] {
        println!("cargo:rerun-if-changed=src/codec/asset_file.{extension}");
    }
    let mut asset = compile("asset_file", "src/codec/asset_file.b", "src", object("asset_file"));
    asset.inputs.push(jobs.iter().position(|job| job.name == "path_core").unwrap());
    let asset_file_job = jobs.len();
    jobs.push(asset);
    for extension in ["b", "h"] {
        println!("cargo:rerun-if-changed=src/codec/asset_format.{extension}");
    }
    let mut asset_format = compile("asset_format", "src/codec/asset_format.b", "src", object("asset_format"));
    asset_format.inputs.extend([asset_file_job, shared_type_layout_job]);
    jobs.push(asset_format);
    let source = "library/blink/windows/cpu_collective";
    for extension in ["b", "h"] {
        println!("cargo:rerun-if-changed=../../{source}.{extension}");
    }
    let mut collective = compile(
        "cpu_collective", &format!("../../{source}.b"), "../../library", object("cpu_collective"),
    );
    collective.inputs.push(jobs.iter().position(|job| job.name == "builtin_type").unwrap());
    jobs.push(collective);
    let unicode = jobs.len();
    for extension in ["b", "h"] {
        println!("cargo:rerun-if-changed=../../library/blink/unicode_scalar.{extension}");
    }
    jobs.push(compile("unicode_scalar", "../../library/blink/unicode_scalar.b",
        "../../library", object("unicode_scalar")));
    for (name, dependencies, instances) in [
        ("names", &[][..], &[
            "sort_rows<u64>", "sort_rows<u32>", "sort_rows<array<u64,3>>",
            "sort_rows<array<u64,4>>", "sort_rows<array<u64,5>>", "sort_rows<address>",
            "sort_rows<array<u32,7>>", "sort_rows<array<f64,6>>",
        ][..]),
        ("ordered_tree", &[][..], &[][..]),
        ("host_file", &["path_core"][..], &[][..]),
        ("host_sdk", &["host_file", "path_core"][..], &[][..]),
        ("plugin_json", &["unicode_scalar"][..], &[
            "equal_ascii<2>", "equal_ascii<3>", "equal_ascii<4>", "equal_ascii<5>",
            "equal_ascii<6>", "equal_ascii<7>", "equal_ascii<8>", "equal_ascii<9>",
            "equal_ascii<11>", "equal_ascii<12>", "equal_ascii<14>", "equal_ascii<18>",
            "equal_ascii<23>", "equal_ascii<25>",
        ][..]),
        ("plugin_package", &["plugin_json", "path_core"][..], &[
            "select_artifact<12,11>", "select_artifact<14,11>", "select_artifact<18,11>",
            "next_artifact<14,11>", "next_artifact<9,6>",
        ][..]),
        ("plugin_paths", &["plugin_json", "plugin_package", "path_core", "host_file"][..], &[
            "join_ascii<1>", "join_ascii<15>", "join_ascii<31>", "join_ascii<40>",
        ][..]),
        ("plugin_dependencies", &["plugin_json", "plugin_package", "plugin_paths", "path_core"][..], &[][..]),
        ("plugin_inputs", &["host_file", "ordered_tree", "plugin_json", "plugin_package",
            "plugin_paths", "plugin_dependencies", "path_core"][..], &[][..]),
        ("gpu_plugin", &["host_file", "plugin_dependencies", "plugin_json", "plugin_package", "plugin_paths"][..], &[][..]),
    ] {
        for extension in ["b", "h"] {
            println!("cargo:rerun-if-changed=src/bootstrap/{name}.{extension}");
        }
        let mut job = compile(name, &format!("src/bootstrap/{name}.b"), "src", object(name));
        job.inputs.extend(dependencies.iter().map(|input| {
            jobs.iter().position(|producer| producer.name == *input).unwrap()
        }));
        job.instances = instances;
        jobs.push(job);
    }
    let target_start = jobs.len();
    let compiler_start = if linker {
        for extension in ["b", "h"] {
            println!("cargo:rerun-if-changed=../../library/blink/windows/process_core.{extension}");
        }
        let mut process = compile("process_core", "../../library/blink/windows/process_core.b",
            "../../library", object("process_core"));
        process.inputs.push(unicode);
        jobs.push(process);
        jobs.extend(TARGET_MODULES.iter().map(|&name| {
            for extension in ["b", "h"] {
                println!("cargo:rerun-if-changed=src/bootstrap/{name}.{extension}");
            }
            compile(name, &format!("src/bootstrap/{name}.b"), "src", object(name))
        }));
        let compiler_start = jobs.len();
        if compiler {
            println!("cargo:rerun-if-changed=src/bootstrap");
            println!("cargo:rerun-if-changed=../../library/blink");
            jobs.extend(COMPILER_MODULES.iter().map(|&name| {
                compile(name, &format!("src/bootstrap/{name}.b"), "src", object(name))
            }));
        }
        for index in target_start + 1..jobs.len() {
            let name = jobs[index].name;
            let inputs: &[&str] = match name {
                "condition_index" => &["proof_facts", "clause_storage", "fact_key", "ordered_tree"],
                "active_types" => &["names", "ordered_tree"],
                "type_reference" => &["signatures", "source_bind", "clause_storage"],
                "c_function" => &["value_format"],
                "type_value" => &["active_types", "ordered_tree", "instance_domain", "shared_type_layout", "clause_storage"],
                "type_families" => &["active_types"],
                "aggregate_positions" => &["clause_storage", "fact_key", "proof_facts", "ownership_position", "builtin_type", "ordered_tree"],
                "aggregate_proof" => &["aggregate_positions", "clause_storage", "fact_key", "proof_origins", "ownership_position", "ordered_tree"],
                "proof_columns" => &["proof_facts", "ordered_tree"],
                "scalar_values" => &["builtin_type"],
                "proof_range_storage" => &["scalar_ranges"],
                "integer_ranges" => &["scalar_values", "scalar_ranges", "known_bits"],
                "known_bits" => &["scalar_values", "scalar_ranges", "builtin_type", "fact_key", "proof_facts"],
                "float_ranges" => &["scalar_values", "scalar_ranges", "builtin_type", "fact_key"],
                "float_proofs" => &["scalar_values", "scalar_ranges", "builtin_type", "float_ranges", "scalar_fold", "fact_key", "proof_facts", "proof_range_storage", "integer_ranges", "known_bits"],
                "fact_key" => &["builtin_type", "scalar_values"],
                "scalar_fold" => &["builtin_type", "scalar_ranges", "fact_key", "proof_facts", "ordered_tree", "proof_range_storage", "scalar_values", "integer_ranges", "known_bits", "float_ranges"],
                "proof_ranges" => &["scalar_ranges", "proof_columns", "proof_range_storage"],
                "branch_refinement" => &["proof_facts", "proof_origins", "fact_key", "output_bindings", "scalar_fold", "builtin_type", "scalar_ranges", "condition_slots", "clause_storage", "proof_ranges", "ordered_tree", "scalar_values", "proof_range_storage", "condition_required_evaluate"],
                "prefix_facts" => &["element_proofs", "proof_facts", "common_facts", "proof_origins", "shared_type_layout", "type_layout", "names", "clause_storage", "fact_key", "scalar_fold", "scalar_ranges", "condition_slots", "branch_refinement", "ordered_tree", "scalar_values", "proof_range_storage", "proof_ranges", "proof_columns", "known_bits"],
                "ownership_position" => &["fact_key"],
                "ownership_projection" => &["numeric_literal"],
                "ownership_presence" => &["ownership_position", "fact_key", "clause_storage", "proof_facts", "ordered_tree"],
                "clause_storage" => &["proof_facts", "fact_key", "numeric_bounds", "output_bindings", "ordered_tree"],
                "capture_inputs" => &["declarations", "ordered_tree", "module_load"],
                "source_call" => &["names", "ownership_projection", "clause_storage"],
                "output_bindings" => &["fact_key", "proof_facts", "proof_origins", "ordered_tree"],
                "length_proof" => &["output_bindings", "fact_key", "proof_facts", "scalar_fold", "builtin_type", "scalar_ranges", "ordered_tree", "proof_range_storage"],
                "proof_origins" => &["fact_key", "ordered_tree"],
                "proof_domain_join" => &["proof_facts", "fact_key", "scalar_fold", "proof_origins", "ordered_tree", "proof_range_storage", "known_bits"],
                "application_snapshot" => &["ir_dataflow", "source_writes", "scalar_values"],
                "call_aliases" => &["fact_key"],
                "call_arguments" => &["output_bindings", "clause_storage", "proof_origins", "ordered_tree",
                    "borrow_storage", "ast_storage", "signatures", "ir_dataflow", "shared_ir_dataflow", "names"],
                "borrow_storage" => &["ordered_tree", "clause_storage"],
                "call_execution" => &["ordered_tree"],
                "source_writes" => &["ordered_tree", "integer_ranges", "ownership_projection", "clause_storage",
                    "signatures", "fact_key", "proof_facts"],
                "numeric_bounds" => &["fact_key", "proof_facts", "output_bindings", "ordered_tree", "scalar_values", "float_ranges"],
                "contract_apply" => &["condition_index"],
                "build_graph" => &["ordered_tree"],
                "proof_facts" => &["ordered_tree", "fact_key"],
                "compiled_task_inputs" => &["names", "ordered_tree"],
                "compiled_relation" => &["ordered_tree"],
                "relation_order" => &["compiled_relation", "clause_storage", "ordered_tree"],
                "stage_fusion" => &["ordered_tree", "ir_reduction"],
                "value_proof_capture" => &["fact_key", "ordered_tree", "proof_facts", "proof_origins", "proof_columns", "proof_ranges", "proof_range_storage", "known_bits", "scalar_fold", "condition_slots", "clause_storage", "value_conditions", "branch_refinement", "scalar_ranges"],
                "task_callbacks" => &["shared_ir_dataflow"],
                "task_parameters" => &["compiled_task_inputs", "type_layout", "shared_type_layout", "ordered_tree", "names", "fact_key", "output_bindings", "integer_ranges"],
                "task_sources" => &["clause_storage", "proof_facts", "fact_key", "condition_index", "ordered_tree", "proof_range_storage", "scalar_fold"],
                "predicate_cases" => &["clause_storage", "condition_evaluation", "fact_key", "ordered_tree", "proof_facts", "scalar_values", "proof_range_storage", "float_ranges", "scalar_fold", "condition_slots", "value_conditions", "builtin_type", "scalar_ranges"],
                "canonical_terms" => &["condition_index", "clause_storage", "proof_facts", "fact_key", "numeric_bounds", "ordered_tree"],
                "condition_contract" => &["clause_storage", "fact_key", "scalar_values"],
                "condition_evaluation" => &["clause_storage", "proof_facts", "fact_key", "ordered_tree"],
                "value_conditions" => &["fact_key", "scalar_fold", "proof_facts", "scalar_ranges", "clause_storage", "numeric_bounds", "ordered_tree"],
                "call_projection" => &["clause_storage", "proof_facts", "ordered_tree"],
                "frame_layout" => &["private_slots"],
                "spirv_envelope" => &["private_slots"],
                "spirv_stage" => &["spirv_envelope", "scan_roles"],
                "private_slots" => &["ordered_tree"],
                "view_liveness_store" => &["ordered_tree"],
                "view_liveness_expression" => &["view_liveness_store"],
                "view_liveness" => &["view_liveness_store", "view_liveness_expression"],
                "private_liveness" => &["ir_dataflow", "ordered_tree", "private_slots"],
                "tile_liveness" => &["shared_ir_dataflow", "ordered_tree", "private_slots", "private_liveness"],
                "dead_values" => &["ir_dataflow", "ordered_tree", "private_slots"],
                "coloring" => &["ordered_tree", "scalar_values", "private_slots"],
                "condition_search" => &["condition_index", "clause_storage", "proof_facts", "fact_key", "numeric_bounds", "ordered_tree"],
                "condition_query_plan" => &["condition_index", "clause_storage", "fact_key", "names", "ordered_tree", "proof_facts"],
                "condition_topology" => &["condition_search", "condition_query_plan", "condition_index", "clause_storage",
                    "proof_facts", "fact_key", "numeric_bounds", "output_bindings", "names", "scalar_fold", "ordered_tree"],
                "condition_relation_expression" => &["proof_facts", "fact_key", "output_bindings",
                    "numeric_bounds", "integer_ranges", "scalar_ranges", "builtin_type", "ordered_tree", "clause_storage"],
                "condition_relation_bounds" => &["condition_relation_expression", "builtin_type", "fact_key", "integer_ranges", "numeric_bounds", "ordered_tree", "proof_facts"],
                "condition_relation_source" => &["condition_relation_expression", "clause_storage", "proof_facts",
                    "fact_key", "numeric_bounds", "integer_ranges", "scalar_ranges", "builtin_type", "ordered_tree"],
                "device_graph_layout" | "device_batch" | "device_pool" => &["names"],
                "device_readback" => &["device_batch"],
                "device_dispatch" => &["device_batch", "device_readback"],
                "device_graph_source" => &["device_batch", "device_graph_layout",
                    "device_graph_members", "device_graph_rows"],
                "device_graph_rows" => &["condition_index", "device_condition_symbols", "device_graph_members",
                    "ordered_tree", "output_bindings"],
                "device_graph_members" => &["condition_index", "device_condition_symbols", "ordered_tree", "output_bindings"],
                "device_graph_results" => &["device_graph_members", "device_condition_symbols",
                    "fact_key", "proof_facts"],
                "device_condition_symbols" => &["condition_relation_expression", "fact_key", "names",
                    "ordered_tree", "proof_facts", "builtin_type"],
                "condition_required_facts" => &["common_facts", "fact_key", "numeric_bounds", "output_bindings", "proof_facts", "ordered_tree"],
                "condition_required" => &["condition_required_facts"],
                "condition_required_evaluate" => &["condition_required", "condition_required_facts", "condition_closure", "condition_topology", "clause_storage", "proof_facts", "ordered_tree", "numeric_bounds", "output_bindings"],
                "condition_closure" => &["condition_required_facts", "fact_key", "numeric_bounds", "output_bindings", "proof_facts", "ordered_tree", "condition_relation_bounds"],
                "proof_projection" => &["ordered_tree", "clause_storage", "proof_facts", "fact_key", "numeric_bounds", "output_bindings", "scalar_ranges", "proof_range_storage"],
                "proof_sources" => &["proof_projection", "proof_columns", "value_proof_capture", "value_conditions", "proof_range_storage", "proof_origins", "ordered_tree", "fact_key", "condition_slots", "clause_storage"],
                "output_proof_aliases" => &["ordered_tree", "condition_slots", "clause_storage", "fact_key", "proof_projection", "proof_sources", "proof_columns"],
                "common_facts" => &["fact_key", "proof_facts", "output_bindings", "ordered_tree", "known_bits"],
                "contract_condition" => &["scalar_values"],
                "condition_codec" => &["value_wire", "contract_codec", "condition_index", "clause_storage", "proof_facts", "ordered_tree"],
                "condition_order" => &["condition_index", "condition_evaluation", "contract_codec", "clause_storage", "fact_key", "proof_facts", "ordered_tree"],
                "element_proofs" => &["ordered_tree", "value_wire", "proof_columns",
                    "proof_origins", "proof_ranges", "clause_storage"],
                "native_model" => &["contract_codec", "element_proofs"],
                "contract_codec" => &["proof_origins", "value_wire", "fact_key", "proof_facts", "ordered_tree", "proof_range_storage", "clause_storage", "condition_evaluation"],
                "condition_slots" => &["ordered_tree", "proof_facts", "fact_key", "clause_storage", "condition_index", "output_bindings", "proof_origins", "scalar_values"],
                "compiler_slots" => &["names"],
                "artifact_publish" => {
                    &["path_core", "host_file", "metadata", "names"]
                }
                "metadata_read" => &["coff_read"],
                "bindings" => &["names"],
                "coff_format" => &["bindings"],
                "coff" => &["bindings", "coff_format"],
                "coff_write" => &["bindings", "coff_format", "metadata"],
                "native_import" => &["archive", "bindings", "names", "coff", "coff_format", "coff_write", "host_file", "object_read", "unicode_scalar"],
                "ir_dataflow" => &["shared_ir_dataflow"],
                "ir_control" => &["ir_dataflow", "shared_ir_dataflow", "shared_type_layout"],
                "ir_rewrite" => &["ir_dataflow", "shared_ir_dataflow", "shared_type_layout"],
                "ir_reduction" => &["ir_dataflow", "ir_rewrite", "shared_ir_dataflow"],
                "ir_pipeline" => &["ir_dataflow", "ir_rewrite", "ir_tiles", "shared_ir_dataflow", "shared_type_layout", "stage_fusion", "builtin_type"],
                "ir_call_effects" => &["ir_dataflow", "shared_ir_dataflow", "shared_type_layout"],
                "ir_failure" => &["ir_call_effects", "shared_ir_dataflow", "shared_type_layout"],
                "ir_tiles" => &["ir_rewrite", "shared_ir_dataflow", "shared_type_layout", "builtin_type"],
                "ir_reads" => &["ir_dataflow", "shared_ir_dataflow"],
                "ir_sdk_resources" => &["ir_dataflow", "shared_ir_dataflow", "shared_type_layout", "builtin_type"],
                "ir_return_alias" => &["ir_dataflow", "shared_ir_dataflow"],
                "shader_requirements" => &["shared_type_layout", "shared_ir_dataflow", "names"],
                "native_entries" => &["coloring", "cpu_range", "frame_layout", "private_liveness", "private_slots", "x64_instruction"],
                "cpu_range" => &["shared_ir_dataflow"],
                "x64_instruction" => &["shared_ir_dataflow", "scalar_values", "private_slots"],
                "object_emit" => &["bindings", "unwind", "x64_instruction"],
                "msvc_link" => {
                    &[
                        "artifact_encoding", "bindings", "export_output", "host_file", "host_sdk",
                        "metadata", "names", "native_select", "native_resources", "path_core",
                    ]
                }
                "dll_output" => &["bindings", "coff", "type_layout", "object_emit", "unwind", "x64_instruction", "coff_format", "coff_write"],
                "resource_factory" => &["bindings", "coff", "object_emit", "unwind", "x64_instruction", "coff_format", "coff_write"],
                "object_read" => &["bindings", "coff_read", "metadata_read", "names", "build_digest", "text_core", "archive", "coff", "coff_format", "coff_write"],
                "build_digest" => &["text_core"],
                "build_dependencies" => &["build_digest", "declarations", "names", "metadata_read", "coff_read", "ordered_tree"],
                "stack_report" => &["names", "bindings", "combine"],
                "entry_contracts" => &["bindings", "native_select", "ordered_tree", "value_wire"],
                "native_resources" => &["bindings", "coff", "metadata", "names", "coff_format", "coff_write"],
                "spirv_observation" => &["bindings", "scan_roles"],
                "spirv_reports" => &["artifact_buffer", "spirv_observation"],
                "artifact_encoding" => &["artifact_buffer", "bindings", "text_core"],
                "cpu_observation" => &["artifact_encoding", "build_digest"],
                "coff_observation" => &["artifact_encoding", "build_digest", "abi_observation_read", "bindings", "coff_format", "coff_read", "coff_write"],
                "source_observation" => &["artifact_encoding", "build_digest", "text_core"],
                "source_observation_read" => &["source_observation", "artifact_encoding"],
                "abi_observation" => &["artifact_encoding"],
                "operation_observation" => &["artifact_encoding"],
                "operation_observation_read" => &["operation_observation", "source_observation_read", "source_observation", "artifact_encoding"],
                "abi_observation_read" => &["abi_observation", "operation_observation_read", "operation_observation", "source_observation_read", "source_observation", "artifact_encoding"],
                "export_output" => {
                    &["host_file", "path_core"]
                }
                "command_arguments" => &["process_core"],
                "cli" => {
                    &["artifact_buffer", "artifact_encoding", "spirv_observation", "spirv_reports", "spirv_file",
                        "export_output", "program_description", "host_file", "metadata_read", "build_digest", "number_text", "command_arguments", "process_core"]
                }
                "spirv_file" => {
                    &["spirv_observation", "spirv_reports", "host_file", "path_core"]
                }
                "pe" => &["coff_read", "combine"],
                "function_body" => &["names", "ordered_tree"],
                "parser" => &["unicode_scalar", "lexer", "ast_storage"],
                "source_parse" => &["parser", "lexer", "ast_storage"],
                _ => &[],
            };
            for &input in inputs {
                let producer = jobs
                    .iter()
                    .position(|producer| producer.name == input)
                    .ok_or_else(|| {
                        io::Error::other(format!("B引导模块{name}缺少对象生产者{input}"))
                    })?;
                jobs[index].inputs.push(producer);
            }
            if name == "fact_key" {
                jobs[index].instances = &["order_fact<0>", "order_fact<1>"];
            }
            if name == "command_arguments" {
                jobs[index].instances = &[
                    "is_token<2>", "is_token<3>", "is_token<4>", "is_token<5>", "is_token<6>",
                    "is_token<7>", "is_token<8>", "is_token<9>", "is_token<10>", "is_token<14>",
                    "is_token<16>", "is_token<21>",
                ];
            }
        }
        compiler_start
    } else {
        target_start
    };
    let mut archives = vec![Archive { output: &value_archive, members: 0..target_start }];
    if linker {
        archives.push(Archive { output: &target_archive, members: target_start..compiler_start });
        println!("cargo:rustc-link-lib=static=blink_compiled_targets");
    }
    if compiler {
        archives.push(Archive { output: &compiler_archive, members: compiler_start..jobs.len() });
    }
    let library = fs::canonicalize("../../library")?;
    bootstrap_jobs::run(&seed, &jobs, &archives, &library, cargo)?;
    if compiler {
        println!("cargo:rustc-link-lib=static=blink_compiler_bootstrap");
        let mut identity = compiler_identity::Identity::new()?;
        for archive in [value_archive, target_archive, compiler_archive] {
            identity.library(&mut fs::File::open(archive)?, io::sink())?;
        }
        compiler_identity::emit(identity)?;
    }
    Ok(())
}

const TARGET_MODULES: &[&str] = &[
    "compiled_task_inputs",
    "compiled_relation",
    "archive",
    "coff_format",
    "coff",
    "coff_write",
    "metadata",
    "bindings",
    "metadata_read",
    "object_read",
    "combine",
    "pe",
    "native_import",
    "native_resources",
    "artifact_buffer",
    "artifact_encoding",
    "native_select",
    "entry_contracts",
    "runtime_report",
    "msvc_link",
    "export_output",
    "command_arguments",
    "build_digest",
    "stack_report",
    "scalar_values",
    "proof_range_storage",
    "proof_columns",
    "proof_ranges",
    "float_ranges",
    "native_model",
    "fact_key",
    "proof_facts",
    "proof_origins",
    "output_bindings",
    "condition_index",
    "clause_storage",
    "contract_codec",
    "condition_codec",
    "condition_order",
    "canonical_terms",
    "numeric_bounds",
    "condition_evaluation",
    "condition_contract",
    "borrow_storage",
    "contract_apply",
    "condition_slots",
    "element_proofs",
];

const COMPILER_MODULES: &[&str] = &[
    "lexer",
    "ast_storage",
    "parser",
    "source_parse",
    "signatures",
    "type_families",
    "type_layout",
    "integer_ranges",
    "known_bits",
    "float_proofs",
    "scalar_fold",
    "constant_evaluation",
    "source_call",
    "call_aliases",
    "call_arguments",
    "call_execution",
    "function_body",
    "return_exit",
    "written_output",
    "object_emit",
    "dll_output",
    "resource_factory",
    "instance_domain",
    "unwind",
    "frame_layout",
    "world_evaluation",
    "x64_instruction",
    "dead_values",
    "coloring",
    "spirv_envelope",
    "spirv_stage",
    "spirv_observation",
    "spirv_reports",
    "cpu_observation",
    "coff_observation",
    "source_observation",
    "source_observation_read",
    "abi_observation",
    "operation_observation",
    "operation_observation_read",
    "abi_observation_read",
    "spirv_file",
    "static_uses",
    "compiler_slots",
    "artifact_publish",
    "module_load",
    "ir_dataflow",
    "ir_control",
    "ir_rewrite",
    "ir_reduction",
    "ir_pipeline",
    "ir_call_effects",
    "ir_failure",
    "ir_tiles",
    "ir_reads",
    "ir_sdk_resources",
    "ir_return_alias",
    "shader_requirements",
    "cpu_range",
    "native_entries",
    "application_snapshot",
    "private_slots",
    "private_liveness",
    "tile_liveness",
    "stage_fusion",
    "source_bind",
    "generic_bindings",
    "declarations",
    "capture_inputs",
    "type_reference",
    "c_function",
    "type_value",
    "generic_instance",
    "participation",
    "program_description",
    "cli",
    "numeric_literal",
    "build_graph",
    "build_schedule",
    "build_dependencies",
    "view_liveness_store",
    "view_liveness_expression",
    "view_liveness",
    "relation_order",
    "view_call_topology",
    "return_scope",
    "source_writes",
    "operator_types",
    "contract_condition",
    "ownership_position",
    "ownership_presence",
    "ownership_path",
    "ownership_projection",
    "ownership_storage",
    "ownership_release",
    "ownership_cleanup",
    "dataset_drop",
    "task_completion",
    "task_callbacks",
    "task_lower",
    "native_canonical",
    "function_inputs",
    "task_parameters",
    "ownership_payload",
    "ownership_place",
    "active_types",
    "prefix_facts",
    "branch_refinement",
    "value_proof_capture",
    "aggregate_positions",
    "aggregate_proof",
    "length_proof",
    "condition_search",
    "condition_query_plan",
    "condition_topology",
    "condition_relation_expression",
    "condition_relation_bounds",
    "condition_relation_source",
    "device_graph_layout",
    "device_batch",
    "device_readback",
    "device_grants",
    "device_reply",
    "device_pool",
    "device_dispatch",
    "device_condition_symbols",
    "device_graph_members",
    "device_graph_results",
    "device_graph_rows",
    "device_graph_source",
    "condition_required_facts",
    "condition_required",
    "condition_required_evaluate",
    "condition_closure",
    "call_projection",
    "proof_projection",
    "proof_sources",
    "output_proof_aliases",
    "value_conditions",
    "predicate_cases",
    "task_sources",
    "common_facts",
    "proof_domain_join",
];

fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=src/build/bootstrap_jobs.rs");
    let out = PathBuf::from(env::var_os("OUT_DIR").ok_or("缺少OUT_DIR")?);
    let linker = env::var_os("CARGO_FEATURE_LINKER").is_some();
    let compiler = env::var_os("CARGO_FEATURE_COMPILER").is_some();
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=blink_value_format");
    native_modules(&out, linker, compiler)
}
