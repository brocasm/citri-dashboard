import { defineConfig } from 'vite';
import { sveltekit } from '@sveltejs/kit/vite';
import adapter from '@sveltejs/adapter-static';
import tailwindcss from '@tailwindcss/vite';

// Kit 3: adapter/paths configured through the sveltekit() plugin (no svelte.config.js).
// paths.base '/monitor' + relative:false → emitted asset URLs are root-absolute
// /monitor/_app/... (works for both /monitor and /monitor/). No SPA fallback.
export default defineConfig({
  plugins: [
    tailwindcss(),
    sveltekit({
      adapter: adapter({
        pages: 'build',
        assets: 'build',
        fallback: undefined,
        strict: true,
        precompress: false
      }),
      paths: { base: '/monitor', relative: false },
      // deterministic version.json + index.html for a reproducible committed build
      version: { name: 'citri-dashboard' }
    })
  ]
});
