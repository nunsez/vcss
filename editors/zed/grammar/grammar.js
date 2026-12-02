/**
 * @file vcss grammar for tree-sitter
 * Derived from tree-sitter-scss (MIT, Copyright (c) 2024 Amaan Qureshi).
 * @license MIT
 */

/// <reference types="tree-sitter-cli/dsl" />
// @ts-check

const CSS = require('tree-sitter-css/grammar');

module.exports = grammar(CSS, {
  name: 'vcss',

  externals: ($, original) => original.concat([
    $._concat,
  ]),

  conflicts: $ => [
    [$.declaration, $._value],
    [$._query, $._value],
    [$.at_rule, $._value],
    [$.at_rule, $.nesting_selector],
    [$._at_rule_prelude_item, $.nesting_selector],
    [$._value, $._at_rule_prelude_item],
    [$._value, $._range_value],
    [$.call_expression, $._range_call_expression],
    [$.grid_value, $.vcss_list_value],
    [$.declaration, $.rule_set],
  ],

  rules: {
    _top_level_item: ($, original) => choice(
      original,
      $.postcss_statement,
      $.variable_declaration,
      $.use_statement,
      $.forward_statement,
      $.mixin_statement,
      $.include_statement,
      $.container_statement,
      $.layer_statement,
      $.scope_statement,
      $.page_statement,
      $.custom_property_declaration,
      $.function_statement,
      $.return_statement,
      $.extend_statement,
      $.error_statement,
      $.warn_statement,
      $.debug_statement,
      $.at_root_statement,
      $.if_statement,
      $.each_statement,
      $.for_statement,
      $.while_statement,
      $.content_statement,
    ),

    _block_item: ($, original) => choice(
      original,
      $.variable_declaration,
      $.mixin_statement,
      $.include_statement,
      $.container_statement,
      $.layer_statement,
      $.scope_statement,
      $.page_statement,
      $.custom_property_declaration,
      $.keyframe_block,
      $.function_statement,
      $.return_statement,
      $.extend_statement,
      $.error_statement,
      $.warn_statement,
      $.debug_statement,
      $.at_root_statement,
      $.if_statement,
      $.each_statement,
      $.for_statement,
      $.while_statement,
      $.content_statement,
    ),

    // Selectors

    _selector: ($, original) => choice(
      original,
      $.placeholder,
    ),

    class_selector: $ => prec(1, seq(
      optional($._selector),
      choice('.', $.nesting_selector),
      alias(choice($.identifier, $._concatenated_identifier), $.class_name),
    )),

    pseudo_class_selector: $ => seq(
      optional($._selector),
      alias($._pseudo_class_selector_colon, ':'),
      alias($.identifier, $.class_name),
      optional(alias($.pseudo_class_arguments, $.arguments)),
    ),

    // Declarations

    // Custom properties get their own declaration rule and a distinct token:
    // otherwise a map value like `--x: { a: b }` is parsed as a selector
    // followed by a block. The token also spans `$name` and `#{expr}`, so
    // `--bs-$name` and `--bs-#{$name}-suffix` stay one property name.
    custom_property_declaration: $ => prec(20, seq(
      alias(token(prec(2, seq('--', /[a-zA-Z-][a-zA-Z0-9$#{}-]*/))), $.property_name),
      ':',
      $._value,
      repeat(seq(optional(','), $._value)),
      optional($.important),
      ';',
    )),

    variable_declaration: $ => prec(15, seq(
      field('name', $.variable),
      choice(':=', '='),
      $._value,
      repeat(seq(optional(','), $._value)),
      optional($.important),
      ';',
    )),

    declaration: $ => prec(10, seq(
      alias(
        choice($.identifier, $.variable, $._concatenated_identifier),
        $.property_name,
      ),
      ':',
      $._value,
      repeat(seq(optional(','), $._value)),
      optional($.important),
      ';',
    )),

    // Media queries

    // Media Queries Level 4 range syntax: (width >= 600px),
    // (400px < width < 700px).
    _range_value: $ => choice(
      alias($.identifier, $.plain_value),
      $.integer_value,
      $.float_value,
      $.color_value,
      $.string_value,
      $._range_call_expression,
      $.parenthesized_value,
      $.variable,
      $.interpolation,
      $.url_value,
    ),

    feature_query: $ => prec(1, seq(
      '(',
      choice(
        seq(alias($.identifier, $.feature_name), ':', repeat1($._value)),
        seq(
          $._range_value,
          repeat1(seq(
            choice('<', '>', '<=', '>=', '='),
            $._range_value,
          )),
        ),
      ),
      ')',
    )),

    // Container style queries: style(--theme: dark).
    style_query: $ => prec(1, seq(
      'style',
      token.immediate('('),
      alias($.identifier, $.property_name),
      ':',
      $._value,
      ')',
    )),

    _query: ($, original) => choice(
      original,
      prec(-1, $.interpolation),
      prec(-1, $._concatenated_identifier),
      prec(1, $.style_query),
    ),

    // Property Values

    _value: ($, original) => choice(
      original,
      prec(1, $.interpolation),
      prec(2, $.interpolated_unit),
      prec(2, $.unary_expression),
      prec(2, $.map_value),
      prec(1, $.url_value),
      prec(-1, choice(
        $.nesting_selector,
        $._concatenated_identifier,
        $.list_value,
        $.vcss_list_value,
        $.range_expression,
      )),
      $.variable,
    ),

    _at_rule_prelude_item: $ => choice(
      prec(2, $.feature_query),
      prec(2, $.style_query),
      $.call_expression,
      $.string_value,
      $.color_value,
      $.integer_value,
      $.float_value,
      $.interpolation,
      $.unary_expression,
      $.vcss_list_value,
      $.variable,
      alias($.identifier, $.plain_value),
      $.important,
      token(prec(1, 'and')),
      token(prec(1, 'or')),
      ',', ':', '/', '*', '=', '>', '<', '+', '-', '!', '%', '.', '#', '&',
    ),

    // Generic fallback for CSS at-rules that do not have a dedicated rule
    // (e.g. @font-feature-values, @-moz-document, @tailwind). The prelude is
    // deliberately permissive, but stops at the block or semicolon.
    at_rule: $ => prec(-2, seq(
      $.at_keyword,
      repeat($._at_rule_prelude_item),
      choice(';', $.block),
    )),

    // Modern @import preludes include layer(), supports() and media queries.
    import_statement: $ => prec(1, seq(
      '@import',
      repeat1($._at_rule_prelude_item),
      ';',
    )),

    container_statement: $ => seq(
      '@container',
      optional(alias($.identifier, $.container_name)),
      sep1(',', $._query),
      $.block,
    ),

    layer_statement: $ => seq(
      '@layer',
      optional(sep1(',', $._query)),
      choice(';', $.block),
    ),

    // @scope is present in newer tree-sitter-css releases; define it here so
    // the grammar also generates against tree-sitter-css 0.23.x.
    scope_statement: $ => seq(
      '@scope',
      optional(seq(
        '(',
        $._selector,
        ')',
        optional(seq('to', '(', $._selector, ')')),
      )),
      $.block,
    ),

    page_statement: $ => seq(
      '@page',
      optional(sep1(',', $._selector)),
      $.block,
    ),

    // The '%' unit must win over the '%' modulo operator when it directly
    // follows a number (100% vs 7 % 3).
    unit: _ => token.immediate(prec(1, /[a-zA-Z%]+/)),

    // Keyframe selectors may be comma separated (0%, 50%, 100%).
    keyframe_block: ($, original) => seq(
      sep1(',', choice($.from, $.to, $.integer_value)),
      $.block,
    ),

    // Keyframe names may be interpolated or concatenated in vcss. Inside a
    // mixin, a keyframes block may contain @content and other vcss directives.
    keyframe_block_list: ($, original) => seq(
      '{',
      repeat(choice(
        $.keyframe_block,
        $.content_statement,
        $.include_statement,
        $.each_statement,
        $.if_statement,
        $.warn_statement,
        $.error_statement,
      )),
      '}',
    ),

    keyframes_statement: ($, original) => seq(
      choice(
        '@keyframes',
        alias(/@[-a-z]+keyframes/, $.at_keyword),
      ),
      alias(choice($.identifier, $.variable, $._concatenated_identifier), $.keyframes_name),
      $.keyframe_block_list,
    ),

    // Pseudo-element names may be interpolated or concatenated in vcss.
    pseudo_element_selector: ($, original) => seq(
      optional($._selector),
      '::',
      alias(choice($.identifier, $._concatenated_identifier), $.tag_name),
      optional(alias($.pseudo_element_arguments, $.arguments)),
    ),

    // Interpolation followed immediately by a unit, e.g. #{$value}%.
    interpolated_unit: $ => prec(2, seq(
      $.interpolation,
      $.unit,
    )),

    // Interpolation inside url() is treated as raw URL text.
    url_value: $ => prec(1, seq(
      'url(',
      repeat(choice(
        $.interpolation,
        $.string_value,
        /[^)#]+/,
      )),
      ')',
    )),

    use_statement: $ => seq(
      '@use',
      $._value,
      optional(seq('as', $.identifier)),
      optional(seq('with', $.config)),
      ';',
    ),

    forward_statement: $ => seq(
      '@forward',
      $._value,
      optional(seq('as', alias($._forward_prefix, $.identifier), token.immediate('-'), '*')),
      optional(seq('show', sep1(',', $.forward_name))),
      optional(seq('hide', sep1(',', $.forward_name))),
      optional(seq('with', $.config)),
      ';',
    ),

    forward_name: $ => choice(
      $.variable,
      seq($.identifier, optional(seq('as', alias($._forward_prefix, $.identifier), token.immediate('-'), '*'))),
    ),

    // A forward prefix may contain hyphens, but must stop before the final
    // "-*" marker. Using `identifier` here would greedily consume the hyphen.
    _forward_prefix: _ => token(prec(1, /[a-zA-Z_-](?:[a-zA-Z0-9_-]*[a-zA-Z0-9_])?/)),

    config: $ => seq(
      '(',
      sep1(',', seq($.variable, ':', $._value)),
      optional(','),
      ')',
    ),

    mixin_statement: $ => seq(
      '@mixin',
      field('name', $.identifier),
      optional($.parameters),
      $.block,
    ),

    include_statement: $ => seq(
      '@include',
      $.qualified_identifier,
      optional(alias($._include_arguments, $.arguments)),
      optional(seq('using', $.parameters)),
      choice($.block, ';'),
    ),

    content_statement: $ => seq(
      '@content',
      optional(alias($._include_arguments, $.arguments)),
      ';',
    ),

    qualified_identifier: $ => seq(
      $.identifier,
      repeat(seq('.', $.identifier)),
    ),

    _include_arguments: $ => seq(
      token.immediate('('),
      sep1(',', alias($._include_argument, $.argument)),
      optional(','),
      token.immediate(')'),
    ),

    _include_argument: $ => seq(
      optional(seq(field('name', $.variable), ':')),
      field('value', $._value),
    ),

    function_statement: $ => seq(
      '@function',
      field('name', $.identifier),
      optional($.parameters),
      $.block,
    ),

    parameters: $ => seq('(', sep1(',', $.parameter), optional(','), ')'),

    parameter: $ => seq(
      $.variable,
      optional(seq(
        ':',
        field('default', $._value),
      )),
    ),

    return_statement: $ => seq('@return', $._value, ';'),

    extend_statement: $ => seq(
      '@extend',
      choice($._value, $.class_selector, $.placeholder),
      ';',
    ),

    error_statement: $ => seq('@error', $._value, ';'),

    warn_statement: $ => seq('@warn', $._value, ';'),

    debug_statement: $ => seq('@debug', $._value, ';'),

    at_root_statement: $ => seq(
      '@at-root',
      choice($._selector, $._value),
      $.block,
    ),

    if_statement: $ => seq(
      '@if',
      field('condition', $._value),
      $.block,
      repeat($.else_if_clause),
      optional($.else_clause),
    ),

    else_if_clause: $ => seq(
      '@else',
      'if',
      field('condition', $._value),
      $.block,
    ),

    else_clause: $ => seq('@else', $.block),

    each_statement: $ => seq(
      '@each',
      optional(seq(field('key', $.variable), ',')),
      field('value', $.variable),
      'in',
      $._value,
      $.block,
    ),

    for_statement: $ => seq(
      '@for',
      $.variable,
      'from',
      field('from', $._value),
      'through',
      field('through', $._value),
      $.block,
    ),

    while_statement: $ => seq('@while', $._value, $.block),

    call_expression: $ => seq(
      alias(choice($.identifier, $.plain_value), $.function_name),
      $.arguments,
    ),

    // Restricted call used in query preludes: a plain_value function name
    // would greedily match a colon (e.g. `min-width:`) and break the query.
    _range_call_expression: $ => seq(
      alias($.identifier, $.function_name),
      $.arguments,
    ),

    binary_expression: $ => prec.left(seq(
      $._value,
      choice(
        '+', '-', '*', '/', '%', '==', '<', '>', '!=', '<=', '>=',
        token(prec(1, 'and')),
        token(prec(1, 'or')),
      ),
      $._value,
    )),

    unary_expression: $ => prec(2, seq(
      token(prec(1, 'not')),
      $._value,
    )),

    list_value: $ => seq(
      '(',
      sep2(',', $._value),
      optional(','),
      ')',
    ),

    vcss_list_value: $ => seq(
      '[',
      optional(seq(
        sep1(',', $._value),
        optional(','),
      )),
      ']',
    ),

    map_value: $ => prec(2, seq(
      '(',
      optional(seq(
        sep1(',', seq($._map_key, ':', $._value)),
        optional(','),
      )),
      ')',
    )),

    // Map keys are numbers or text. Do not use `$._value` here: its
    // `plain_value` token also matches ':' and would swallow the separator.
    _map_key: $ => choice(
      $.variable,
      $.interpolation,
      $.string_value,
      $.color_value,
      $.integer_value,
      $.float_value,
      alias($._map_key_identifier, $.identifier),
    ),

    _map_key_identifier: _ => token(prec(2, /[a-zA-Z_-][a-zA-Z0-9_-]*/)),

    range_expression: $ => prec.left(seq($._value, '..', $._value)),

    // The token skips quoted/raw strings and one level of nested braces, so
    // `#{ "a}b" }` and `#{ {a: 1}[a] }` stay one interpolation. Tree-sitter
    // tokens cannot balance arbitrary nesting; the compiler's scanner remains
    // the authority for deeply nested expressions.
    interpolation: _ => token(prec(10, /#\{(?:[^}"'`{}]|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|`(?:[^`\\]|\\[\s\S])*`|\{[^{}]*\})*\}/)),

    // Raw literals are backtick-delimited and may contain newlines. The whole
    // literal is one token: braces and `#{}` inside it are content, not
    // structure. A backslash escapes the next byte, so `\`` closes nothing.
    raw_string: _ => token(prec(1, /`(?:[^`\\]|\\[\s\S])*`/)),

    // Raw literals are valid wherever a quoted string is valid.
    string_value: ($, original) => choice(original, $.raw_string),

    placeholder: $ => seq('%', $.identifier),

    _concatenated_identifier: $ => choice(
      seq(
        $.identifier,
        repeat1(seq(
          $._concat,
          choice($.interpolation, $.variable, $.identifier, alias(token.immediate('-'), $.identifier)),
        )),
      ),
      seq(
        $.interpolation,
        repeat(seq(
          $._concat,
          choice($.interpolation, $.variable, $.identifier, alias(token.immediate('-'), $.identifier)),
        )),
      ),
    ),

    variable: _ => /([a-zA-Z_-][a-zA-Z0-9_-]*\.)?\$[a-zA-Z_-][a-zA-Z0-9_-]*/,
  },
});

/**
 * Creates a rule to match one or more of the rules separated by `separator`
 *
 * @param {RuleOrLiteral} separator
 *
 * @param {RuleOrLiteral} rule
 *
 * @return {SeqRule}
 *
 */
function sep1(separator, rule) {
  return seq(rule, repeat(seq(separator, rule)));
}

/**
 * Creates a rule to match two or more of the rules separated by `separator`
 *
 * @param {RuleOrLiteral} separator
 *
 * @param {RuleOrLiteral} rules
 *
 * @return {SeqRule}
 */
function sep2(separator, rules) {
  return seq(rules, repeat1(seq(separator, rules)));
}
