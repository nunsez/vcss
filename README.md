# vcss

CSS-препроцессор на V: переменные, условия, циклы, шаблоны, интерполяция.
Один бинарник, ноль зависимостей, без Node.

Спецификация языка: [SPEC.md](SPEC.md).

## Сборка

```sh
v build -prod -o vcss ./cmd/cli

# с LSP:
v -d langserver build -prod -o vcss ./cmd/cli
```

## Использование

```
vcss [options] <input>

  <input>              путь к .vcss, или - для stdin
  -o, --out <path>     записать в файл; - = stdout (по умолчанию)
  -h, --help           справка
  -V, --version        версия
  --                   конец флагов
```

```sh
vcss app.vcss                 # stdout
vcss app.vcss -o app.css      # атомарная запись в файл
vcss - -o app.css             # stdin -> файл
```

`-o` создаёт родительские каталоги. При ошибке компиляции файл не трогается.

## Пример

```vcss
$brand: #06c;
$names: [sm, md, lg];
$sizes: [4px, 8px, 16px];

@each $i, $name in $names {
  .m-#{$name} { margin: #{$sizes[$i]}; }
}

.card {
  color: #{$brand};
  padding: 0 16px;
  @media (min-width: 40em) {
    padding: 0 24px;
  }
}
```

```sh
vcss example.vcss
```

```css
.m-sm {
  margin: 4px;
}
.m-md {
  margin: 8px;
}
.m-lg {
  margin: 16px;
}
.card {
  color: #06c;
  padding: 0 16px;
  @media (min-width: 40em) {
    padding: 0 24px;
  }
}
```

Вывод сохраняет вложенность: v1 не сплющивает селекторы и не обрабатывает `&`.
Он рассчитан на нативный CSS Nesting.

## `@use`, `@forward` и `@import`

- `@use "x.vcss"` — подключает модуль один раз. Переменные и миксины доступны
  через namespace: `x.$brand`, `@include x.button`.
- `@use "x.vcss" as t` — явный namespace.
- `@use "x.vcss" with ($brand: #06c)` — конфигурация top-level `!default`.
- `@use "reset.css"` — raw CSS-модуль, вставляется один раз без разбора.
- `@forward "x.vcss"` — реэкспорт модуля для barrel-файлов.
  Поддерживаются `show`, `hide`, `as prefix-*`, `with (...)`.
- `@import` — обычный CSS passthrough. vcss **не читает диск** и не проверяет
  позицию `@import`.

```vcss
/* tokens.vcss */
$brand: #06c !default;
@mixin button { color: #{$brand}; }

/* app.vcss */
@use "tokens.vcss" with ($brand: #c00);
.btn { @include tokens.button; }
```

Модуль подключается один раз на компиляцию: его CSS не дублируется. Для
повторной вставки CSS используйте `@mixin` + `@include`.

Встроенные модули:

```vcss
@use "vcss:list"; /* list.length/get/join/append/to-text */
@use "vcss:map";  /* map.get */
@use "vcss:math"; /* math.round/floor/ceil/abs */
```

## Целевые браузеры

Вывод v1 рассчитан на браузеры с нативным CSS Nesting и объявлениями после
вложенных правил:

- Chrome 120+
- Safari 17.2+
- Firefox 117+

Если используется `@scope`, нужны Chrome 118+, Safari 17.4+, Firefox 128+.
Точные версии стоит сверить по caniuse для вашего проекта.

## Тесты

```sh
v test .
```

Тесты включают golden-набор (`tests/golden/`), идемпотентность, negative-кейсы
по категориям ошибок, loader и CLI.

## Возможности v1.x

- `--flatten` — плоский CSS и поддержка `&` (BEM, `&:hover`, `& + &`).
- Арифметика `+ - * / %` в выражениях с проверкой единиц.
- `@mixin` / `@include` с позиционными аргументами и значениями по умолчанию.
- Срезы списков и отрицательные индексы: `$list[2..4]`, `$list[-1]`.
- `vcss fmt` — идемпотентное форматирование, `--verify` для CI.
- `--deps`, `--deps=json`, `--debug`, `--watch`, `--check`.
- `--source-map` (sidecar `<out>.map`).
- `--root` и `--no-io` для безопасной компиляции.
- `vcss lsp` — диагностика, hover, definition, completion, formatting
  (сборка с `-d langserver`).
- npm-обёртка в `npm/`, подсветка для VS Code/Neovim в `editors/`.

```sh
vcss --flatten app.vcss -o app.css
vcss --deps=json app.vcss
vcss --check app.vcss
vcss fmt --verify app.vcss
```

Подробности: [docs/](docs/), [примеры](examples/).
