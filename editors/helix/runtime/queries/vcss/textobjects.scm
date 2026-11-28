(mixin_statement
  (block) @function.inside) @function.around

(function_statement
  (block) @function.inside) @function.around

(include_statement
  (block) @function.inside) @function.around

(parameters
  ((_) @parameter.inside . ","? @parameter.around) @parameter.around)

(arguments
  ((_) @parameter.inside . ","? @parameter.around) @parameter.around)

(comment) @comment.inside
(comment)+ @comment.around
