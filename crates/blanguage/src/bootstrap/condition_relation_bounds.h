module bootstrap.condition_relation_bounds;
import bootstrap.condition_relation_expression;
import bootstrap.ordered_tree;

enum RelationFactsResult:u32 { Impossible()=0; Facts(OrderedTree)=1; };
RelationFactsResult relation_facts(address roots,address facts) on cpu;
