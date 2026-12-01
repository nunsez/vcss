; Comments
[(comment) (js_comment)] @comment

; Strings and interpolation
(string_value) @string
(raw_string) @string
(string_content) @string
(escape_sequence) @string.escape
(interpolation) @string.special

; Variables and values
(variable) @variable
(parameter (variable) @variable.parameter)
(argument name: (variable) @variable.parameter)
(each_statement key: (variable) @variable.parameter)
(each_statement value: (variable) @variable.parameter)
(property_name) @variable.other.member
(important) @keyword
(variable_flag) @keyword
(unit) @type

; Selectors
(class_name) @label
(id_name) @label
(tag_name) @tag
(universal_selector) @tag
(attribute_name) @attribute
(attribute_selector (plain_value) @string)
(nesting_selector) @variable.other.member
(placeholder) @label
(pseudo_class_selector (class_name) @function)
(namespace_name) @namespace
(feature_name) @variable.other.member
(container_name) @variable.parameter

; Functions and mixins
(function_name) @function
(call_expression (function_name) @function.call)
(mixin_statement name: (identifier) @function)
(include_statement (qualified_identifier) @function.call)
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

"@use" @keyword.control.import
"@forward" @keyword.control.import
"@import" @keyword.control.import
"@include" @keyword
"@mixin" @keyword
"@content" @keyword
"@extend" @keyword
"@at-root" @keyword
"@charset" @keyword
"@namespace" @keyword
"@function" @keyword
"@if" @keyword.control.conditional
"@else" @keyword.control.conditional
"@each" @keyword.control.repeat
"@for" @keyword.control.repeat
"@while" @keyword.control.repeat
"@return" @keyword.control.return
"@warn" @function.macro
"@error" @function.macro
"@debug" @function.macro

; Keywords
["in" "from" "to" "through" "using" "as" "with" "show" "hide"] @keyword
["and" "or" "not" "only"] @keyword.operator
"if" @keyword.control.conditional

; Numbers and colors
(integer_value) @constant.numeric.integer
(float_value) @constant.numeric.float
(color_value) @string.special

; Operators and punctuation
(binary_expression ["+" "-" "*" "/" "==" "!=" "<" ">" "<=" ">="] @operator)
(range_expression ".." @operator)

["{" "}" "[" "]" "(" ")"] @punctuation.bracket
[":" "::" ";" ","] @punctuation.delimiter
