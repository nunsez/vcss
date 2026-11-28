if exists('b:current_syntax')
  finish
endif

syn case match

syn region vcssComment start="/\*" end="\*/" contains=@Spell
syn region vcssString start=/"/ skip=/\\"/ end=/"/ contains=vcssInterpolation
syn region vcssString start=/'/ skip=/\\'/ end=/'/ contains=vcssInterpolation
syn region vcssInterpolation start=/#{/ end=/}/ contains=vcssVariable,vcssModule,vcssFunction,vcssNumber,vcssOperator

syn match vcssAtRule /@[A-Za-z_-][A-Za-z0-9_-]*/
syn match vcssControlAtRule /@\(use\|forward\|mixin\|include\|if\|else\|each\|content\|warn\|error\)\>/
syn match vcssUnsupportedAtRule /@\(load\|with\|function\|extend\|at-root\|debug\|while\|for\)\>/
syn match vcssMixinName /\(@mixin\s\+\)\@<=[A-Za-z_-][A-Za-z0-9_-]*/
syn match vcssIncludeName /\(@include\s\+\)\@<=\%([A-Za-z_-][A-Za-z0-9_-]*\.\)\?[A-Za-z_-][A-Za-z0-9_-]*/

syn match vcssFlag /!\(default\|global\|important\)\>/
syn match vcssVariable /\$[A-Za-z_-][A-Za-z0-9_-]*/
syn match vcssModule /\b[A-Za-z_-][A-Za-z0-9_-]*\.\ze\$/
syn match vcssFunction /\b[A-Za-z_-][A-Za-z0-9_-]*\ze\s*(/
syn match vcssKeyword /\b\(true\|false\|null\|and\|or\|not\|in\|using\|as\|with\|show\|hide\|if\|else\)\>/

syn match vcssColor /#[0-9a-fA-F]\{3,8}\>/
syn match vcssNumber /[+-]\?\d\+\(\.\d\+\)\=\([eE][+-]\?\d\+\)\=\(%\|[A-Za-z]\+\)\=/

syn match vcssProperty /\%(^\|[;{,]\)\s*\zs[A-Za-z-][A-Za-z0-9-]*\ze\s*:/
syn match vcssCustomProperty /\%(^\|[;{,]\)\s*\zs--[A-Za-z-][A-Za-z0-9-]*\ze\s*:/

syn match vcssParent /&/
syn match vcssClass /\.[A-Za-z_-][A-Za-z0-9_-]*/
syn match vcssId /#[A-Za-z_-][A-Za-z0-9_-]*/
syn match vcssPseudo /::\?[A-Za-z-][A-Za-z0-9-]*/

syn match vcssOperator /==\|!=\|>=\|<=\|>\|</
syn match vcssOperator /\s\zs[-+*/%]\ze\s/
syn match vcssPunctuation /[{}()\[\];,]/

hi def link vcssComment Comment
hi def link vcssString String
hi def link vcssInterpolation Special
hi def link vcssAtRule Keyword
hi def link vcssControlAtRule Keyword
hi def link vcssUnsupportedAtRule Error
hi def link vcssMixinName Function
hi def link vcssIncludeName Function
hi def link vcssFlag Keyword
hi def link vcssVariable Identifier
hi def link vcssModule Include
hi def link vcssFunction Function
hi def link vcssKeyword Keyword
hi def link vcssColor Constant
hi def link vcssNumber Number
hi def link vcssProperty Type
hi def link vcssCustomProperty Identifier
hi def link vcssParent Keyword
hi def link vcssClass Identifier
hi def link vcssId Identifier
hi def link vcssPseudo Special
hi def link vcssOperator Operator
hi def link vcssPunctuation Delimiter

syn sync minlines=100

let b:current_syntax = 'vcss'
