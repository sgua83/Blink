module bootstrap.ownership_release;

Kind value_kind(address value) on cpu {
    u32 kind=returned_item(value).kind;
    if(kind==4){return Kind::Owned;}
    if(kind==3){return Kind::Data;}
    return Kind::Other;
}
State ownership(address value) on cpu {
    u32 state=unsafe_position<u32>(value);
    if(state==1){return State::Owned;}
    if(state==3){return State::Conditional;}
    return State::Inactive;
}
extern "C" Cursor start() on cpu {return Cursor(0,0u64);}
extern "C" Entry entry(u32 may_own,u32 pending,u32 stored_words) on cpu {
    if(may_own!=0&&pending!=0&&stored_words!=0){return Entry::ErrorPosition;}
    return Entry::Present;
}
extern "C" Step<Need> step(Cursor state,address value,address owner,address ty,u32 placed,FieldHost fields) on cpu
    requires nonzero(fields.types.inspect) requires nonzero(fields.types.child) requires nonzero(fields.part) {
    Cursor cursor=state;
    if(cursor.phase==0){
        Kind kind=value_kind(value);
        if(kind==Kind::Other){return Step<Need>(cursor,Need::Complete);}
        State ownership_state=ownership(owner);
        if(ownership_state==State::Conditional){return Step<Need>(cursor,Need::Conditional);}
        if(ownership_state!=State::Owned){return Step<Need>(cursor,Need::Complete);}
        if(kind==Kind::Data){cursor.phase=1;return Step<Need>(cursor,Need::Frame);}
        cursor.phase=2;
    }
    if(cursor.phase==1){return Step<Need>(cursor,Need::Data);}
    if(cursor.phase==2||cursor.phase==3){
        TypeNode shape=fields.types.inspect(ty);
        bool load=cursor.phase==2&&placed!=0&&(shape.task!=0||shape.cleanup!=0||shape.variants!=0u64);
        cursor.phase=3;
        if(load){return Step<Need>(cursor,Need::Load);}
        if(shape.task!=0){return Step<Need>(cursor,Need::Task);}
        if(shape.cleanup!=0){return Step<Need>(cursor,Need::User);}
        if(shape.variants!=0u64){cursor.phase=20;return Step<Need>(cursor,Need::ClearPlace);}
        cursor.index=shape.array!=0?u64(shape.count):shape.fields;
        cursor.phase=10;
    }
    if(cursor.phase==10){
        while(cursor.index!=0u64){
            cursor.index-=1u64;
            if(contains(fields.part(ty,cursor.index).value,Property::Resources,fields.types)!=0){
                cursor.phase=12;
                return Step<Need>(cursor,Need::Unpack);
            }
        }
        return Step<Need>(cursor,Need::Complete);
    }
    if(cursor.phase==12){cursor.phase=13;return Step<Need>(cursor,Need::Forget);}
    if(cursor.phase==13){cursor.phase=14;return Step<Need>(cursor,Need::Borrow);}
    if(cursor.phase==14){cursor.phase=10;return Step<Need>(cursor,Need::Recurse);}
    return Step<Need>(cursor,Need::Variant);
}
extern "C" Step<VariantNeed> variant_step(Cursor state,VariantFacts facts) on cpu {
    Cursor cursor=state;
    if(cursor.phase==0){
        if(cursor.index+1u64==facts.count){cursor.phase=20;return Step<VariantNeed>(cursor,VariantNeed::Unpack);}
        cursor.phase=1;return Step<VariantNeed>(cursor,VariantNeed::Condition);
    }
    if(cursor.phase==1){
        if(facts.known==2){cursor.phase=20;return Step<VariantNeed>(cursor,VariantNeed::Unpack);}
        if(facts.known==1){cursor.phase=30;return Step<VariantNeed>(cursor,VariantNeed::Rest);}
        cursor.phase=2;return Step<VariantNeed>(cursor,VariantNeed::Outer);
    }
    if(cursor.phase==2){cursor.phase=3;return Step<VariantNeed>(cursor,VariantNeed::Unpack);}
    if(cursor.phase==3){cursor.phase=4;return Step<VariantNeed>(cursor,VariantNeed::Drop);}
    if(cursor.phase==4){cursor.phase=5;return Step<VariantNeed>(cursor,VariantNeed::Yes);}
    if(cursor.phase==5){cursor.phase=6;return Step<VariantNeed>(cursor,VariantNeed::Rest);}
    if(cursor.phase==6){cursor.phase=30;return Step<VariantNeed>(cursor,VariantNeed::Emit);}
    if(cursor.phase==20){cursor.phase=30;return Step<VariantNeed>(cursor,VariantNeed::Drop);}
    return Step<VariantNeed>(cursor,VariantNeed::Complete);
}
extern "C" Step<UserNeed> user_step(Cursor state,address payload) on cpu {
    Cursor cursor=state;
    if(cursor.phase==0){cursor.phase=1;return Step<UserNeed>(cursor,UserNeed::Payload);}
    if(cursor.phase==1){
        cursor.phase=2;
        Kind kind=value_kind(payload);
        if(kind==Kind::Data){return Step<UserNeed>(cursor,UserNeed::MovableData);}
        if(kind==Kind::Owned){return Step<UserNeed>(cursor,UserNeed::MovableTree);}
    }
    if(cursor.phase==2){cursor.phase=3;return Step<UserNeed>(cursor,UserNeed::Argument);}
    if(cursor.phase==3){cursor.phase=4;return Step<UserNeed>(cursor,UserNeed::Instance);}
    if(cursor.phase==4){cursor.phase=5;return Step<UserNeed>(cursor,UserNeed::Invoke);}
    return Step<UserNeed>(cursor,UserNeed::Complete);
}
