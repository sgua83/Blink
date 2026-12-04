use blanguage::Compiler;
use blcompute::compiler_devices::{Grant, Image};
use std::{io, num::NonZeroU32};

pub(super) fn attach(compiler: Compiler) -> io::Result<Compiler> {
    // A selected compilation and its inherited bootstrap invocation use the same grants.
    let Some(selection) = std::env::var_os("BLINK_BOOTSTRAP_GPUS") else {
        return Ok(compiler);
    };
    let selection = selection.to_str().ok_or_else(|| {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            "Vulkan adapter list is not UTF-8",
        )
    })?;
    let mut inventory = None;
    let grants = selection
        .split(',')
        .map(|specification| grant(specification, &mut inventory))
        .collect::<io::Result<Vec<_>>>()?;
    let image = unsafe {
        Image::from_compiler_output_bytes(include_bytes!(concat!(
            env!("OUT_DIR"),
            "/compiler_proof.blri"
        )))
    }?;
    // The package builds this image from the solver paired with the request layout.
    unsafe { blcompute::compiler_devices::attach(compiler, grants, image) }
}

fn grant(specification: &str, inventory: &mut Option<Vec<[u8; 16]>>) -> io::Result<Grant> {
    let invalid = || {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            "GPU grant requires adapter[:steps[:bytes[:lanes]]]",
        )
    };
    let mut fields = specification.split(':');
    let adapter = adapter_identity(fields.next().unwrap(), inventory)?;
    let steps = fields
        .next()
        .filter(|field| !field.is_empty())
        .map(str::parse::<NonZeroU32>)
        .transpose()
        .map_err(|_| invalid())?;
    let bytes = fields
        .next()
        .filter(|field| !field.is_empty())
        .map(str::parse::<u64>)
        .transpose()
        .map_err(|_| invalid())?;
    let lanes = fields
        .next()
        .filter(|field| !field.is_empty())
        .map(str::parse::<NonZeroU32>)
        .transpose()
        .map_err(|_| invalid())?
        .unwrap_or(NonZeroU32::MIN);
    if fields.next().is_some() {
        return Err(invalid());
    }
    Ok(Grant {
        adapter,
        steps,
        bytes,
        lanes,
    })
}

fn adapter_identity(text: &str, inventory: &mut Option<Vec<[u8; 16]>>) -> io::Result<[u8; 16]> {
    let invalid = || {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            "Vulkan adapter needs a local index or a 32-digit UUID",
        )
    };
    if text.len() == 32 && text.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        let mut identity = [0; 16];
        for (index, byte) in identity.iter_mut().enumerate() {
            *byte =
                u8::from_str_radix(&text[index * 2..index * 2 + 2], 16).map_err(|_| invalid())?;
        }
        return Ok(identity);
    }
    let index: usize = text.parse().map_err(|_| invalid())?;
    let devices = match inventory {
        Some(devices) => devices,
        slot @ None => {
            let physical = blcompute::vulkan::Instance::new()
                .map_err(io::Error::other)?
                .physical_devices()
                .map_err(io::Error::other)?;
            let devices = physical
                .iter()
                .map(|adapter| adapter.device_uuid())
                .collect::<blcompute::Result<Vec<_>>>()
                .map_err(io::Error::other)?;
            slot.insert(devices)
        }
    };
    devices
        .get(index)
        .copied()
        .ok_or_else(|| io::Error::other("requested Vulkan adapter is absent"))
}
