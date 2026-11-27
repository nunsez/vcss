# vcss

CSS-препроцессор на V: переменные, условия, циклы, шаблоны, интерполяция.
Один бинарник, ноль зависимостей, без Node.

Спецификация языка: [SPEC.md](SPEC.md).

## Сборка

```sh
v build -prod -o vcss ./cmd/cli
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

## `@load` и `@import`

- `@load "x.vcss"` — файл **разбирается** как vcss; переменные верхнего уровня
  попадают в текущую область. Это способ собирать токены и партиалы.
- `@load "x.css"` (или файл без расширения) — файл вставляется **дословно**,
  без разбора и интерполяции.
- `@import` — обычный CSS passthrough. vcss **не читает диск** и не проверяет
  позицию `@import`.

Партиал с параметрами вызывается так:

```vcss
@with {
  $color: #06c;
  @load "card.vcss";
}
```

`@with` изолирует область: переменные партиала не утекают наружу.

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
