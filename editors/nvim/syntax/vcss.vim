if exists('b:current_syntax')
  finish
endif
syn match vcssComment /\/\*.*\*\//
syn region vcssString start=/"/ skip=/\\"/ end=/"/
syn region vcssString start=/'/ skip=/\\'/ end=/'/
syn match vcssVariable /\$[A-Za-z_][A-Za-z0-9_-]*/
syn match vcssAtRule /@[A-Za-z_-][A-Za-z0-9_-]*/
syn match vcssNumber /[+-]\=\d\+\(\.\d\+\)\=\([A-Za-z%]\+\)\=/
hi def link vcssComment Comment
hi def link vcssString String
hi def link vcssVariable Identifier
hi def link vcssAtRule Keyword
hi def link vcssNumber Number
let b:current_syntax = 'vcss'
