module bootstrap.source_writes_calls;
import codec.builtin_type;

T node<T>(StorageView storage, u64 offset) on cpu {
    return unsafe_position<T>(at(storage.nodes, offset));
}
bool spelling<const N:u32>(StorageView storage, bootstrap.ast_storage::Text text, read array<u8,N> expected) on cpu {
    let token = source_text(storage, text);
    if (token.length != u64(N)) { return false; }
    for (i in 0..N) {
        if (unsafe_position<u8>(at(token.bytes, u64(i))) != expected[i]) { return false; }
    }
    return true;
}
bool position_access(Access access) on cpu {
    return access == Access::Write || access == Access::InOut;
}
ParamNode parameter(SignatureNode declaration, Slice parameters, u64 index) on cpu {
    return node<ParamNode>(declaration.storage, member(declaration.storage, parameters, index));
}
Access declared_access(ParamNode value) on cpu {
    if (value.access == 0) { return Access::Value; }
    if (value.access == 1) { return Access::Read; }
    if (value.access == 2) { return Access::Write; }
    if (value.access == 3) { return Access::InOut; }
    return Access::Atomic;
}
struct IndirectArgument { u64 index; Access access; };
IndirectArgument next_indirect_effect(u64 first, u64 end, address function, bool declared,
    cfn<Access,address,u64> ensures memory(read) parameter_access) on cpu
    requires nonzero(parameter_access) {
    u64 index = first;
    while (index < end) {
        let access = parameter_access(function, index);
        if (position_access(access) || (declared && access == Access::Read)) {
            return IndirectArgument(index, access);
        }
        index += 1u64;
    }
    return IndirectArgument(end, Access::Value);
}
struct EffectFunctionReference { NameBytes name; Optional<Slice> types; };
EffectFunctionReference effect_function_reference(StorageView storage,ExprRef source) on cpu {
    let absent=Optional<Slice>(0,Slice(0u64,0u64));
    let expression=node<ExprNode>(storage,source.offset);
    match (expression.kind) {
        ExprKind::Name(name) { return EffectFunctionReference(source_text(storage,name),absent); }
        ExprKind::FunctionRef(value) {
            return EffectFunctionReference(source_text(storage,value.name),Optional<Slice>(1,value.types));
        }
        ExprKind::Number(unused) {}
        ExprKind::StaticU32(unused) {}
        ExprKind::Bool(unused) {}
        ExprKind::Member(unused) {}
        ExprKind::Index(unused) {}
        ExprKind::Call(unused) {}
        ExprKind::Invoke(unused) {}
        ExprKind::Construct(unused) {}
        ExprKind::Specialize(unused) {}
        ExprKind::Cooperate(unused) {}
        ExprKind::Target(unused) {}
        ExprKind::Unary(unused) {}
        ExprKind::Binary(unused) {}
        ExprKind::Select(unused) {}
    }
    return EffectFunctionReference(NameBytes(address(),0u64),absent);
}
u32 impl_can_close_factory_effect(SignatureNode declaration) on cpu {
    let function=node<FunctionNode>(declaration.storage,declaration.offset);
    return u32(function.c_abi==0 && function.kind==0 && function.target==1 && function.params.count==1u64
        && declared_access(parameter(declaration,function.params,0u64))==Access::Value);
}
CallCursor impl_start_call(SignatureNode source) on cpu {
    let expression=effect_expression(source);
    let form=expression.kind==EffectExprKind::Invoke ? WriteCallForm::Indirect :
        expression.value==2 ? WriteCallForm::Cooperative :
        expression.value==1 ? WriteCallForm::Specialized : WriteCallForm::Named;
    let syntax=WriteCallSource(form,expression.text,expression.types,expression.arguments,expression.left);
    return CallCursor(0u64,0u64,0,0,Access::Value,source,syntax,0,0);
}
CallStep impl_call_step(SignatureNode source,inout CallCursor cursor,u32 previous,
    IndirectSignature signature, EffectCallHost host) on cpu
    requires nonzero(host.names.declared_type) requires nonzero(host.names.function)
    requires nonzero(host.parameter) requires nonzero(host.uses.mutable_name) requires nonzero(host.empty_extent) {
    let current = u32(host.current != address());
    let call=cursor.syntax;
    let args=call.arguments;
    CallStep step = CallStep(CallAction::Finish, ExprRef(0u64), NameBytes(address(), 0u64),
        Span(0u64, 0u64), Literal(0u64, BuiltinScalar::U32, LiteralError::None),
        Optional<Slice>(0,Slice(0u64,0u64)),args,Access::Value,0,0);
    StorageView storage = source.storage;
    bool indirect=call.form==WriteCallForm::Indirect;
    bool named=call.form==WriteCallForm::Named;
    bool specialized=call.form==WriteCallForm::Specialized;
    bool cooperative=call.form==WriteCallForm::Cooperative;

    if (cursor.phase == 0) {
        cursor.phase = 1;
        if (indirect) { step.action = CallAction::Target; step.value = call.callee; cursor.phase = 4; return step; }
        if (current == 0 && args.count == 1u64 && spelling(storage, call.text, "address_of")) {
            step.action = CallAction::Position; step.value = ExprRef(member(storage, args, 0u64)); return step;
        }
    }
    if (cursor.phase == 1) {
        let name = source_text(storage, call.text);
        bool bound_type = named && bootstrap.generic_bindings::bound_type(host.bindings, name) != address();
        bool value = bound_type || spelling(storage, call.text, "own") || spelling(storage, call.text, "into_inner")
            || spelling(storage, call.text, "try") || spelling(storage, call.text, "Ok")
            || spelling(storage, call.text, "Err") || spelling(storage, call.text, "array");
        cursor.default_access = value || intrinsic_effect_type(name)
            ? Access::Value : Access::Read;
        // Record resolution registers the actual source dependency.
        bool record = (cursor.default_access == Access::Read || specialized)
            && host.names.declared_type(host.context,name) != 0;
        if (record) { cursor.default_access = Access::Value; }
        cursor.phase = bound_type || (specialized && record) ? 18 : 3;
        if (!bound_type && named) { step.action=CallAction::Local; step.name=name; return step; }
    }
    if (cursor.phase == 3) {
        cursor.phase = 4;
        if (signature.typed == 0) {
            let resolution = host.names.function(host.context, source_text(storage, call.text), address_of(cursor.declaration));
            if (resolution == EffectResolution::Unique) {
                cursor.phase = 8; cursor.signature = 2;
                if (current != 0 && !cooperative) {
                    let declared = cursor.declaration;
                    let declaration = node<FunctionNode>(declared.storage, declared.offset);
                    // The sealed declaration encodes ordinary value as kind 0 and GPU as target 2.
                    if (declaration.c_abi == 0 && declaration.kind == 0 && declaration.target != 2) {
                        cursor.instantiated = 1;
                        step.action = CallAction::Instance;
                        step.types = call.types;
                        return step;
                    }
                }
            } else {
                cursor.phase = resolution == EffectResolution::Missing ? 14 : 18;
            }
        }
    }
    if (cursor.phase == 4) {
        if (signature.function == address()) { step.action = CallAction::BadSignature; return step; }
        cursor.signature = 1;
        cursor.phase = 10;
        if (current != 0 && signature.writes_memory != 0) { step.action = CallAction::External; return step; }
    }

    let declared = cursor.declaration;
    Slice parameters = Slice(0u64, 0u64);
    bool external = false;
    if (cursor.signature == 2) {
        FunctionNode declaration = node<FunctionNode>(declared.storage, declared.offset);
        parameters = declaration.params;
        external = declaration.external.present != 0;
    }
    if (cursor.phase == 8) {
        cursor.phase = 11;
        if (cursor.instantiated != 0) {
            u64 i = 0u64;
            while (i < parameters.count && i < args.count) {
                ParamNode param = parameter(declared, parameters, i);
                if (position_access(declared_access(param)) && node<TypeNode>(declared.storage, param.ty.offset).tile == 0) {
                    cursor.phase = 9;
                    step.action = CallAction::ReadOnly; return step;
                }
                i += 1u64;
            }
        }
    }
    if (cursor.phase == 9) {
        cursor.read_only = previous;
        cursor.phase = 11;
    }
    if (cursor.phase == 12) {
        u64 index = cursor.index;
        cursor.index += 1u64; cursor.phase = 11;
        if (cursor.read_only == 0 && (current != 0 || previous == 0)) {
            step.action = CallAction::Position; step.value = ExprRef(member(storage, args, index));
            step.contents = previous; step.local = current; return step;
        }
    }
    if (cursor.phase == 10) {
        let end = min(args.count, signature.parameters);
        let next = next_indirect_effect(cursor.index, end, signature.function, current == 0, host.parameter);
        if (next.index != end) {
            cursor.index = next.index + 1u64;
            step.action = next.access == Access::Read ? CallAction::ReadPlace : CallAction::Position;
            step.value = ExprRef(member(storage, args, next.index));
            step.local = current;
            return step;
        }
        cursor.index = 0u64;
        cursor.phase = indirect ? 22 : 18;
    }
    if (cursor.phase == 11) {
        while (cursor.index < args.count && cursor.index < parameters.count) {
            u64 index = cursor.index;
            ParamNode param = parameter(declared, parameters, index);
            TypeNode ty = node<TypeNode>(declared.storage, param.ty.offset);
            if (position_access(declared_access(param)) && ty.tile == 0) {
                if (ty.dataset == 0) {
                    cursor.phase = 12; step.action = CallAction::Contents;
                    step.value = ExprRef(member(storage, args, index)); return step;
                }
                cursor.index += 1u64;
                if (current != 0 && cursor.read_only == 0) {
                    step.action = CallAction::Position; step.value = ExprRef(member(storage, args, index));
                    step.contents = 1; step.local = current; return step;
                }
            } else {
                cursor.index += 1u64;
                if (current == 0 && declared_access(param) == Access::Read && ty.tile == 0) {
                    step.action = CallAction::ReadPlace;
                    step.value = ExprRef(member(storage, args, index));
                    return step;
                }
            }
        }
        cursor.index = 0u64; cursor.phase = 18;
        if (current != 0 && (!external || function_writes_memory(declared) != 0)) {
            step.action = CallAction::External;
            return step;
        }
    }
    if (cursor.phase == 14) {
        cursor.phase = 16;
        if (current == 0 && args.count >= 2u64 && spelling(storage, call.text, "start_task")) {
            let worker=effect_function_reference(storage,ExprRef(member(storage,args,0u64)));
            if (worker.name.bytes!=address() && worker.types.value.count==0u64
                && host.names.function(host.context,worker.name,address_of(cursor.declaration))==EffectResolution::Unique) {
                cursor.phase=15;
            }
        }
    }
    if (cursor.phase == 15) {
        let worker = cursor.declaration;
        let params = node<FunctionNode>(worker.storage, worker.offset).params;
        while (cursor.parameter < params.count && cursor.index < args.count - 2u64) {
            ParamNode param = parameter(worker, params, cursor.parameter);
            cursor.parameter += 1u64;
            if (declared_access(param) != Access::Value) {
                step.action = CallAction::Position;
                step.value = ExprRef(member(storage, args, cursor.index + 2u64));
                cursor.index += 1u64; return step;
            }
        }
        cursor.index = 0u64; cursor.phase = 16;
    }
    if (cursor.phase == 16) {
        cursor.phase = 18;
        if (args.count == 2u64 && spelling(storage, call.text, "take_last")) {
            step.action = CallAction::Position; step.value = ExprRef(member(storage, args, 1u64)); return step;
        }
    }
    if (cursor.phase == 18) {
        cursor.phase = 19;
        if (specialized && args.count == 2u64 && spelling(storage, call.text, "dataset")) {
            SignatureNode length = SignatureNode(storage, member(storage, args, 0u64));
            EffectExpr extent = effect_expression(length);
            if (extent.kind == EffectExprKind::Name) {
                let name = source_text(storage, extent.text);
                let index = effect_binding(host.locals, name);
                if (index != host.locals.count) {
                    let initial = immutable_effect_initializer(host.locals,index,name,host.uses);
                    if (initial.present != 0) {
                        length = SignatureNode(host.locals.storage, initial.value.offset);
                        extent = effect_expression(length);
                    }
                } else if (current != 0 && host.empty_extent(host.current, name) != 0) {
                    cursor.phase = 23;
                }
            }
            if (extent.kind == EffectExprKind::U32 && extent.value == 0) { cursor.phase = 23; }
            if (extent.kind == EffectExprKind::Number) {
                let text = source_text(length.storage, extent.text);
                let literal = bootstrap.numeric_literal::decode(text.bytes, text.length, false);
                if (literal.error != LiteralError::None) {
                    step.action = CallAction::LengthProblem;
                    step.name = text;
                    step.span = node<ExprNode>(length.storage, length.offset).span;
                    step.literal = literal;
                    return step;
                }
                if (literal.bits == 0u64) { cursor.phase = 23; }
            }
        } else {
            cursor.phase = 23;
        }
    }
    if (cursor.phase == 19) {
        cursor.phase = 23;
        if (current != 0) {
            step.value=ExprRef(member(storage,args,1u64));
            let factory=effect_function_reference(storage,step.value);
            if (factory.name.bytes!=address()
                && host.names.function(host.context,factory.name,address())==EffectResolution::Unique) {
                cursor.phase=20;
                step.action=CallAction::Factory;
                step.types=factory.types;
                step.span=node<ExprNode>(storage,step.value.offset).span;
            } else {
                step.action=CallAction::Generator;
            }
            return step;
        }
    }
    if (cursor.phase == 20) {
        cursor.phase = 21;
        if (previous == 0) {
            step.action = CallAction::FactoryEffects; return step;
        }
        cursor.phase = 23; step.action = CallAction::Generator;
        step.value = ExprRef(member(storage, args, 1u64)); step.contents = previous; return step;
    }
    if (cursor.phase == 21) {
        cursor.phase = 23;
        if (previous == 0) {
            step.action = CallAction::Generator; step.value = ExprRef(member(storage, args, 1u64)); return step;
        }
    }
    if (cursor.phase == 22) {
        cursor.phase = 23;
        step.action = CallAction::Visit; step.value = call.callee; step.access = Access::Read; return step;
    }
    if (cursor.phase == 23) {
        u64 index = cursor.index;
        if (index >= args.count || (indirect && index >= signature.parameters)) { return step; }
        cursor.index += 1u64;
        step.action = CallAction::Visit; step.value = ExprRef(member(storage, args, index));
        if (cursor.signature == 1 && index < signature.parameters) {
            step.access = host.parameter(signature.function, index);
        } else {
            step.access = cursor.signature == 2 && index < parameters.count
                ? declared_access(parameter(declared, parameters, index)) : cursor.default_access;
        }
        return step;
    }
    return step;
}
