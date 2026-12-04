module blink.windows.cpu_collective;

import codec.builtin_type;

struct SummaryRows { address data; u64 count; u64 stride; };
struct SummaryComponent { u32 scalar; u32 offset; };
struct SummaryType {
    address layout;
    u64 components;
    u32 bytes;
    cfn<SummaryComponent,address,u64> component;
};

// Only the actual scalar bytes and metadata in a summary row are initialized.
extern "C" void reduce_summary(SummaryRows rows, SummaryType layout, CollectiveOperation operation, address output)
    on cpu requires nonzero(layout.component);
extern "C" void scan_summary(SummaryRows rows, SummaryType layout, CollectiveOperation operation, u32 segmented)
    on cpu requires nonzero(layout.component);
extern "C" void segmented_summary(SummaryRows rows, SummaryType layout, CollectiveOperation operation,
    u32 count, address output) on cpu requires nonzero(layout.component);
extern "C" void compact_prefix(SummaryRows rows, address output) on cpu;
