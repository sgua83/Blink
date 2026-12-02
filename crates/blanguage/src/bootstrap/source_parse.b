module bootstrap.source_parse;
import bootstrap.lexer;
import bootstrap.parser;

struct ParseSink { address context; cfn<void,address,address,u64> append; };

void parse_literal<const N:u32>(ParseSink output,read array<u8,N> value) on cpu requires nonzero(output.append) {
    output.append(output.context,address_of(value[0]),u64(N));
}

void parse_slice(ParseSink output,address data,Span span) on cpu requires nonzero(output.append) {
    if(span.start!=span.end){
        output.append(output.context,unsafe_address(address_bits(data)+span.start),span.end-span.start);
    }
}

void parse_spelling(ParseSink output,StorageView storage,Text spelling) on cpu requires nonzero(output.append) {
    parse_slice(output,spelling.kind==0 ? storage.source : storage.text,spelling.range);
}

void parse_decimal(ParseSink output,u32 value) on cpu requires nonzero(output.append) {
    array<u8,10> digits;
    address data=address_of(digits[0]);
    u64 at=10u64;
    u32 remaining=value;
    while(at==10u64 || remaining!=0){
        at-=1u64;
        unsafe_position<u8>(unsafe_address(address_bits(data)+at))=u8(48+remaining%10);
        remaining/=10;
    }
    output.append(output.context,unsafe_address(address_bits(data)+at),10u64-at);
}

void report_storage(ParseSink output,StorageError error) on cpu requires nonzero(output.append) {
    parse_literal(output,"B syntax storage error ");
    parse_decimal(output,error.kind);
    parse_literal(output,", native code ");
    parse_decimal(output,error.native_code);
}

void report_lexer(ParseSink output,u32 code) on cpu requires nonzero(output.append) {
    if(code==1){parse_literal(output,"块注释没有结束");}
    else if(code==2){parse_literal(output,"不支持的源字符；标识符使用 ASCII，中文可写在文本字面量或注释中");}
    else if(code==3){parse_literal(output,"字符串没有结束");}
    else{parse_literal(output,"`program` 已从源语言移除，不能用作声明关键字或标识符；请用返回类型定义函数（无返回值用 `void`），并用 `parallel` 表达并行域");}
}

void report_link(ParseSink output,u32 detail) on cpu requires nonzero(output.append) {
    if(detail==1){parse_literal(output,"C ABI 与链接名称使用双引号字符串");}
    else if(detail==2){parse_literal(output,"链接字符串只支持 \\\\ 与 \\\" 转义");}
    else if(detail==3){parse_literal(output,"PE 链接名称需要非 NUL 的 ASCII 字符");}
    else if(detail==4){parse_literal(output,"链接名称不能为空");}
    else if(detail==5){parse_literal(output,"外部函数使用 C ABI");}
    else{parse_literal(output,"extern C 的链接符号需要具体类型，泛型包装写为普通 B 函数");}
}

void report_contract(ParseSink output,u32 detail) on cpu requires nonzero(output.append) {
    if(detail==1){parse_literal(output,"cleanup条件使用纯输入快照与资源长度");}
    else if(detail==2){parse_literal(output,"memory使用none、read、write或inout");}
    else if(detail==3){parse_literal(output,"initialized 条件使用输入值、returned、字段、布尔和纯数值运算；不执行调用或存储访问");}
    else if(detail==4){parse_literal(output,"range端点使用类型化编译期常量及纯数值运算");}
    else if(detail==5){parse_literal(output,"未知接口约束；使用 prefix、nonzero、nonempty、index、range、contiguous、same_length、cleanup、memory 或 initialized");}
    else{parse_literal(output,"cfn合同使用requires nonzero、ensures initialized及ensures memory");}
}

void report_parse(ParseSink output,StorageView storage,ParseError error) on cpu requires nonzero(output.append) {
    if(error.kind==10){
        parse_literal(output,"需要 `");
        parse_spelling(output,storage,error.expected);
        parse_literal(output,"`，实际为 `");
        parse_slice(output,storage.source,error.span);
        parse_literal(output,"`");
    }else if(error.kind==11){parse_literal(output,"需要标识符");}
    else if(error.kind==12){parse_literal(output,"执行目标只能为 cpu、gpu 或 compute");}
    else if(error.kind==13){parse_literal(output,"代码块没有结束");}
    else if(error.kind==14){parse_literal(output,"命名空间限定需要命名路径");}
    else if(error.kind==100){
        parse_literal(output,"重复参数 ");
        parse_spelling(output,storage,error.expected);
    }else if(error.kind==225){report_contract(output,error.detail);}
    else if(error.kind==231){parse_literal(output,"重复的泛型参数");}
    else if(error.kind==232){parse_literal(output,"资源包装不能直接嵌套；子资源通过记录字段表达");}
    else if(error.kind==235){
        if(error.detail==1){parse_literal(output,"编译期值参数当前只支持 u32");}
        else if(error.detail==2){parse_literal(output,"const 参数值域当前使用直接 u32 字面量清单");}
        else{parse_literal(output,"类型参数必须写在 const 参数之前");}
    }else if(error.kind==263){report_link(output,error.detail);}
    else if(error.kind==266){parse_literal(output,"target 的实际执行位置为 cpu 或 gpu");}
    else if(error.kind==385){
        if(error.detail==1){parse_literal(output,"Unicode 转义使用 \\u{十六进制标量}");}
        else if(error.detail==2){parse_literal(output,"Unicode 转义缺少 }");}
        else if(error.detail==3){parse_literal(output,"Unicode 转义必须是有效的十六进制 Unicode 标量");}
        else{parse_literal(output,"文本转义支持 \\\\、\\\"、\\n、\\r、\\t、\\0 和 \\u{标量}");}
    }else if(error.kind==386){
        report_storage(output,error.storage.kind!=0 ? error.storage : error.cleanup);
    }
    if(error.cleanup.kind!=0 && (error.kind!=386 || error.storage.kind!=0)){
        parse_literal(output,"; cleanup ");
        report_storage(output,error.cleanup);
    }
}

extern "C" ParseProduct parse_source(address source,u64 length,ParseMode mode,address context,
    cfn<void,address,address,u64> append) on cpu requires nonzero(append) {
    ParseSink output=ParseSink(context,append);
    StorageError success=StorageError(0,0);
    Span empty=Span(0u64,0u64);
    Text no_text=Text(0,empty);
    Optional<Slice> no_arguments=Optional<Slice>(0,Slice(0u64,0u64));
    ParseProduct product=ParseProduct(address(),0u64,no_text,no_arguments,empty,0,success);
    ScanResult lexed=scan(source,length);
    if(lexed.error!=0){
        report_lexer(output,lexed.error);
        release_tokens(lexed.tokens.rows);
        product.span=Span(lexed.start,lexed.end);
        product.code=lexed.error;
        return product;
    }
    StorageCreate created=create(source,length);
    if(created.error.kind!=0){
        report_storage(output,created.error);
        release_tokens(lexed.tokens.rows);
        product.code=386;
        return product;
    }
    ParseInputs input=ParseInputs(source,lexed.tokens.rows,lexed.tokens.count,created.storage);
    ParseError no_error=ParseError(0,0,success,success,empty,no_text);
    ParseState state=ParseState(0u64,no_error);
    if(mode==ParseMode::Module){product.offset=parse_module(input,state).offset;}
    else if(mode==ParseMode::Type){product.offset=parse_type_query(input,state).offset;}
    else{
        ParsedEntry entry=parse_entry(input,state);
        product.name=entry.name;
        product.arguments=entry.arguments;
    }
    release_tokens(lexed.tokens.rows);
    if(state.error.kind==0){
        product.storage=created.storage;
    }else{
        report_parse(output,view(created.storage),state.error);
        product.span=state.error.span;
        product.code=state.error.kind;
        product.release_error=release(created.storage).error;
    }
    return product;
}
