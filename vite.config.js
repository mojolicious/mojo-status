import vue from '@vitejs/plugin-vue';
import {defineConfig} from 'vite';

// Stable names for committed assets (no node required at install time)
export default defineConfig({
  base: './',
  build: {
    cssCodeSplit: false,
    emptyOutDir: true,
    outDir: 'lib/Mojolicious/Plugin/resources/public/mojo-status/app',
    rollupOptions: {
      input: 'assets/main.js',
      output: {
        assetFileNames: asset => (asset.names[0].endsWith('.css') ? 'status.css' : 'assets/[name][extname]'),
        entryFileNames: 'status.js'
      }
    }
  },
  plugins: [vue()]
});
