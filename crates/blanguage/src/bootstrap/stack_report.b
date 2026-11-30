module bootstrap.stack_report;
import bootstrap.names;

address metric_at(address data,u64 index) on cpu {
    return unsafe_address(address_bits(data)+index*size_of<StackMetric>());
}
address scratch_at(address data,u64 index) on cpu {
    return unsafe_address(address_bits(data)+index*size_of<StackScratch>());
}
StackAmount add_amount(StackAmount value,u64 add) on cpu {
    u64 low=value.low+add;
    return StackAmount(low,value.high+(low<value.low?1u64:0u64));
}
bool less_amount(StackAmount left,StackAmount right) on cpu {
    return left.high<right.high||(left.high==right.high&&left.low<right.low);
}
void raise_amount(address row,StackAmount value) on cpu {
    if(less_amount(unsafe_position<StackMetric>(row).amount,value)){
        unsafe_position<StackMetric>(row).amount=value;
    }
}

void analyze(address context,u64 frames,u64 symbols,u32 has_budget,u64 budget,
    address metrics,address scratch,StackHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call)
    requires nonzero(host.register_frame) requires nonzero(host.register_symbol)
    requires nonzero(host.symbol) requires nonzero(host.position) requires nonzero(host.edge)
    requires nonzero(host.parent_count) requires nonzero(host.parent) requires nonzero(host.notice)
    requires nonzero(host.union_unknown) requires nonzero(host.unknown_empty) {
    u64 index=0u64;
    while(index<frames){
        StackFrame frame=host.frame(context,index);
        if(frame.positioned!=0){host.register_frame(context,index);}
        unsafe_position<StackMetric>(metric_at(metrics,index))=StackMetric(StackAmount(u64(frame.local)+8u64,0u64),0,0,StackBudget::NotSupplied);
        unsafe_position<StackScratch>(scratch_at(scratch,index))=StackScratch(0u64,0u64);
        index+=1u64;
    }
    index=0u64;
    while(index<symbols){host.register_symbol(context,index);index+=1u64;}
    index=0u64;
    while(index<frames){
        StackFrame frame=host.frame(context,index);u64 at=0u64;
        while(at<frame.calls){
            StackCall call=host.call(context,index,at);at+=1u64;
            if(call.kind==StackCallKind::Unreported||call.kind==StackCallKind::Indirect){
                if(call.kind==StackCallKind::Unreported){host.notice(context,index,StackNotice::Unreported,call);}
                else{host.notice(context,index,StackNotice::Indirect,call);}
                raise_amount(metric_at(metrics,index),StackAmount(u64(frame.local)+16u64,0u64));
                continue;
            }
            StackPosition position=StackPosition(call.section,call.start,1);
            if(call.target==StackTarget::Symbol){
                position=host.symbol(context,call.name);
                if(position.present==0){host.notice(context,index,StackNotice::UnresolvedModule,call);}
            }else if(call.target==StackTarget::Import){
                position.present=0;host.notice(context,index,StackNotice::External,call);
            }
            StackIndex child=StackIndex(0u64,0);
            if(position.present!=0){
                child=host.position(context,position);
                if(child.present!=0){
                    host.edge(context,index,child.value,call.kind==StackCallKind::Tail?1:0);
                    unsafe_position<StackScratch>(scratch_at(scratch,index)).pending+=1u64;
                }else{
                    call.section=position.section;call.start=position.start;
                    host.notice(context,index,StackNotice::MissingBody,call);
                }
            }
            if(child.present==0){
                u64 outgoing=call.kind==StackCallKind::Tail?8u64:16u64;
                raise_amount(metric_at(metrics,index),StackAmount(u64(frame.local)+outgoing,0u64));
            }
        }
        index+=1u64;
    }
    u64 head=0u64;u64 tail=0u64;index=0u64;
    while(index<frames){
        if(unsafe_position<StackScratch>(scratch_at(scratch,index)).pending==0u64){
            unsafe_position<StackScratch>(scratch_at(scratch,tail)).ready=index;tail+=1u64;
        }
        index+=1u64;
    }
    while(head<tail){
        u64 child=unsafe_position<StackScratch>(scratch_at(scratch,head)).ready;head+=1u64;
        unsafe_position<StackMetric>(metric_at(metrics,child)).closed=1;
        u64 count=host.parent_count(context,child);u64 at=0u64;
        while(at<count){
            StackParent parent=host.parent(context,child,at);at+=1u64;
            StackFrame frame=host.frame(context,parent.parent);
            u64 local=u64(frame.local)+(parent.tail!=0?0u64:8u64);
            StackAmount amount=add_amount(unsafe_position<StackMetric>(metric_at(metrics,child)).amount,local);
            raise_amount(metric_at(metrics,parent.parent),amount);
            host.union_unknown(context,parent.parent,child);
            address pending=scratch_at(scratch,parent.parent);
            unsafe_position<StackScratch>(pending).pending-=1u64;
            if(unsafe_position<StackScratch>(pending).pending==0u64){
                unsafe_position<StackScratch>(scratch_at(scratch,tail)).ready=parent.parent;tail+=1u64;
            }
        }
    }
    index=0u64;
    while(index<frames){
        address row=metric_at(metrics,index);StackMetric metric=unsafe_position<StackMetric>(row);
        metric.upper=metric.closed!=0&&host.unknown_empty(context,index)!=0?1:0;
        if(has_budget!=0){
            StackFrame frame=host.frame(context,index);
            if(u64(frame.local)+8u64>budget){metric.capacity=StackBudget::LocalExceeds;}
            else if(metric.upper!=0){
                metric.capacity=metric.amount.high==0u64&&metric.amount.low<=budget?StackBudget::UpperFits:StackBudget::UpperExceeds;
            }else{metric.capacity=StackBudget::Unknown;}
        }
        unsafe_position<StackMetric>(row)=metric;index+=1u64;
    }
}

void report_text<const N:u32>(address output, cfn<void,address,address,u64> append,
    read array<u8,N> text) on cpu requires nonzero(append) {
    append(output, address_of(text[0]), u64(N));
}

void report_amount(address output, cfn<void,address,address,u64> append,
    StackAmount amount) on cpu requires nonzero(append) {
    array<u8,39> digits;
    address start = address_of(digits[0]);
    u64 cursor = 39u64;
    u64 high = amount.high;
    u64 low = amount.low;
    // Divide the two-word amount by ten, carrying into each 32-bit limb of low.
    while (cursor == 39u64 || high != 0u64 || low != 0u64) {
        u64 upper = ((high % 10u64) << 32) | (low >> 32);
        u64 lower = ((upper % 10u64) << 32) | (low & 4294967295u64);
        cursor -= 1u64;
        unsafe_position<u8>(unsafe_address(address_bits(start) + cursor)) = u8(48u64 + lower % 10u64);
        low = ((upper / 10u64) << 32) | (lower / 10u64);
        high /= 10u64;
    }
    append(output, unsafe_address(address_bits(start) + cursor), 39u64 - cursor);
}

void report_metric(address output, cfn<void,address,address,u64> append,
    StackAmount amount, u32 known) on cpu requires nonzero(append) {
    if (known != 0) { report_amount(output, append, amount); }
    else { report_text(output, append, "unknown"); }
    report_text(output, append, "\t");
}

struct LabelList { address output; StackLabels group; u32 preceding; };

extern "C" void report_label(address state, StackName label, u32 first,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    LabelList list = unsafe_position<LabelList>(state);
    if (list.group == StackLabels::Callees) {
        if (first != 0) {
            if (list.preceding != 0) { report_text(list.output, append, "; "); }
            report_text(list.output, append, "calls: ");
        } else { report_text(list.output, append, ", "); }
    } else if (first == 0) { report_text(list.output, append, "; "); }
    append(list.output, label.data, label.length);
}

NameBytes report_name(address names, u64 index) on cpu {
    return unsafe_position<NameBytes>(unsafe_address(address_bits(names) + index * size_of<NameBytes>()));
}

address report_ordinal(address order, u64 index) on cpu {
    return unsafe_address(address_bits(order) + index * size_of<u64>());
}

extern "C" bool report_name_before(address left, address right, address names) on cpu {
    u64 a = unsafe_position<u64>(left);
    u64 b = unsafe_position<u64>(right);
    i32 result = compare_name(report_name(names, a), report_name(names, b));
    return result < 0 || (result == 0 && a < b);
}

extern "C" void report(address context,u64 frames,u64 symbols,StackReport input,
    address metrics,address scratch,address names,address output,StackHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.call)
    requires nonzero(host.register_frame) requires nonzero(host.register_symbol)
    requires nonzero(host.symbol) requires nonzero(host.position) requires nonzero(host.edge)
    requires nonzero(host.parent_count) requires nonzero(host.parent) requires nonzero(host.notice)
    requires nonzero(host.union_unknown) requires nonzero(host.unknown_empty)
    requires nonzero(host.labels) requires nonzero(host.append) {
    analyze(context, frames, symbols, input.has_budget, input.budget, metrics, scratch, host);
    report_text(output, host.append, "Blink CPU stack report: ");
    host.append(output, input.name.data, input.name.length);
    report_text(output, host.append, "\nTarget: Windows x64; unit: bytes\n");
    report_text(output, host.append, "Each row starts immediately before calling the named function. Local includes saved registers and outgoing argument space, excluding its 8-byte return address. Known path includes return addresses and stops at unreported calls; it is not a bound on the rest of execution.\n");
    report_text(output, host.append, "Upper is available only for a closed, acyclic reported call graph. A reachable cycle has no established finite bound; it does not assert infinite recursion for an actual input.\n");
    if (input.has_reserve != 0) {
        report_text(output, host.append, "PE stack reserve: ");
        report_amount(output, host.append, StackAmount(input.reserve, 0u64));
        report_text(output, host.append, "; nominal image capacity, not the remaining capacity on an arbitrary caller/thread.\n");
    }
    if (input.has_budget != 0) {
        report_text(output, host.append, "Supplied budget: ");
        report_amount(output, host.append, StackAmount(input.budget, 0u64));
        report_text(output, host.append, "; before an independent call to each named function. The caller owns this remaining-capacity declaration.\n");
    }
    if (frames == 0u64) {
        report_text(output, host.append, "No ordinary CPU function frames in this object. Compute/runtime/native library stack is not established.\n");
    }
    if (input.runtime != 0) {
        report_text(output, host.append, "Compute and resource execution belongs to its runtime/thread owner; its native/Rust stack is not established by this report.\n");
    }
    report_text(output, host.append, "\nFunction\tLocal\tKnown path\tUpper\tCapacity comparison\tUnknown / callees\n");

    u64 at = 0u64;
    while (at < frames) {
        unsafe_position<u64>(report_ordinal(scratch, at)) = at;
        at += 1u64;
    }
    sort_rows<u64>(scratch, frames, names, c_function(report_name_before));
    at = 0u64;
    while (at < frames) {
        u64 index = unsafe_position<u64>(report_ordinal(scratch, at));
        NameBytes name = report_name(names, index);
        StackFrame frame = host.frame(context, index);
        StackMetric metric = unsafe_position<StackMetric>(metric_at(metrics, index));
        host.append(output, name.bytes, name.length);
        report_text(output, host.append, "\t");
        report_metric(output, host.append, StackAmount(u64(frame.local), 0u64), 1);
        report_metric(output, host.append, metric.amount, metric.closed);
        report_metric(output, host.append, metric.amount, metric.upper);
        if (metric.capacity == StackBudget::NotSupplied) {
            report_text(output, host.append, "not supplied\t");
        } else if (metric.capacity == StackBudget::LocalExceeds) {
            report_text(output, host.append, "local alone exceeds if entered\t");
        } else if (metric.capacity == StackBudget::UpperFits) {
            report_text(output, host.append, "closed upper fits supplied budget\t");
        } else if (metric.capacity == StackBudget::UpperExceeds) {
            report_text(output, host.append, "upper exceeds; actual path not established\t");
        } else {
            report_text(output, host.append, "unknown\t");
        }

        LabelList list = LabelList(output, StackLabels::Reasons, 0);
        u32 reasons = host.labels(context, index, StackLabels::Reasons, address_of(list),
            host.append, c_function(report_label));
        if (metric.closed == 0) {
            if (reasons != 0) { report_text(output, host.append, "; "); }
            report_text(output, host.append, "recursion reachable; finite bound not established");
        }
        list = LabelList(output, StackLabels::Callees, reasons != 0 || metric.closed == 0 ? 1 : 0);
        host.labels(context, index, StackLabels::Callees, address_of(list),
            host.append, c_function(report_label));
        report_text(output, host.append, "\n");
        at += 1u64;
    }
}
