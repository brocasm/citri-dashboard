// Scratch build: compile frontend/src/app.css (real file, read-only source).
import { createRequire } from 'node:module';
const require_ = createRequire('/root/workspace/citri-project/citri-dashboard/frontend/package.json');
const { compileAst } = require_('@tailwindcss/node');
import { readFile } from 'node:fs/promises';

const TW = '/root/workspace/citri-project/citri-dashboard/frontend/node_modules/tailwindcss/';
const tw = await Promise.all(['theme.css', 'preflight.css', 'utilities.css'].map((f) => readFile(TW + f, 'utf8')));
const input = await readFile('/root/workspace/citri-project/citri-dashboard/frontend/src/app.css', 'utf8');

const ast = await compileAst(input, {
  base: '/root/workspace/citri-project/citri-dashboard/frontend',
  loadStylesheet(id, base) {
    if (id !== 'tailwindcss') throw new Error('unexpected import ' + id);
    return Promise.resolve({ path: TW + 'index.css', base, content: tw.join('\n'), source: [] });
  },
});
const out = ast.build([
  '.card', '.value', '.wrap', '.num', '.label', '.side-line', '.grid', '.cards',
  '.badge', '.muted', '.fg-info', '.sr-only'
]);
process.stdout.write(out);