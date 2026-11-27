# vcss npm wrapper

This package is a thin Node.js wrapper around the `vcss` binary.

Set `VCSS_BIN` if the binary is not on `PATH`:

```sh
VCSS_BIN=./vcss node -e "require('./npm').compile('$c: red; .a { color: #{$c}; }', { filename: 'app.vcss' }).then(console.log)"
```

API:

```js
const { compile, compileSync } = require('vcss');

await compile(src, { filename: 'app.vcss', root: 'styles', flatten: true, indent: 2 });
compileSync(src, { noIo: true });
```

Options: `filename`, `root`, `noIo`, `flatten`, `indent`.
