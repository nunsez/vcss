; Comments
[(comment) (js_comment)] @comment @spell

; Strings and interpolation
(string_value) @string
(raw_string) @string
(string_content) @string
(escape_sequence) @string.escape
(interpolation) @string.special @variable

; Variables and values
(variable) @variable
(parameter (variable) @variable.parameter)
(argument name: (variable) @variable.parameter)
(each_statement key: (variable) @variable.parameter)
(each_statement value: (variable) @variable.parameter)
(property_name) @property
(color_value) @constant
(integer_value) @number
(float_value) @number
(unit) @type
(important) @keyword
(container_name) @variable.parameter


; Selectors
(class_name) @type
(id_name) @type
(tag_name) @tag
(attribute_name) @attribute
(nesting_selector) @variable.special
(pseudo_class_selector (class_name) @function)

; Functions and mixins
(function_name) @function
(call_expression (function_name) @function)
(mixin_statement name: (identifier) @function)
(include_statement (qualified_identifier) @function)
(function_statement name: (identifier) @function)
(forward_name (identifier) @function)

; At-rules
(at_keyword) @keyword

(media_statement "@media" @keyword)
(supports_statement "@supports" @keyword)
(container_statement "@container" @keyword)
(layer_statement "@layer" @keyword)
(scope_statement "@scope" @keyword)
(page_statement "@page" @keyword)
(keyframes_statement "@keyframes" @keyword)

(use_statement "@use" @keyword)
(forward_statement "@forward" @keyword)
(mixin_statement "@mixin" @keyword)
(include_statement "@include" @keyword)
(content_statement "@content" @keyword)
(if_statement "@if" @keyword)
(else_if_clause "@else" @keyword)
(else_if_clause "if" @keyword)
(else_clause "@else" @keyword)
(each_statement "@each" @keyword)
(warn_statement "@warn" @keyword)
(error_statement "@error" @keyword)

["and" "or" "not" "only"] @keyword.operator
(function_statement "@function" @keyword)
(return_statement "@return" @keyword)
(extend_statement "@extend" @keyword)
(at_root_statement "@at-root" @keyword)
(debug_statement "@debug" @keyword)
(for_statement "@for" @keyword)
(while_statement "@while" @keyword)
