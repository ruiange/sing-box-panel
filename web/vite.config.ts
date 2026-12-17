import { readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { brotliCompressSync, constants, gzipSync } from 'node:zlib'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

const backend = process.env.PANEL_DEV_API ?? 'http://127.0.0.1:8080'

export default defineConfig({
  plugins: [
    react(),
    {
      name: 'panel-compressed-assets',
      apply: 'build',
      async writeBundle({ dir }, bundle) {
        if (!dir) return
        // Compress the final bytes after Vite has rewritten chunk imports.
        for (const name of Object.keys(bundle)) {
          if (!name.endsWith('.js') && !name.endsWith('.css')) continue
          const file = join(dir, name)
          const source = await readFile(file)
          await writeFile(file + '.gz', gzipSync(source, { level: 9 }))
          await writeFile(file + '.br', brotliCompressSync(source, {
            params: {
              [constants.BROTLI_PARAM_MODE]: constants.BROTLI_MODE_TEXT,
              [constants.BROTLI_PARAM_QUALITY]: 10,
            },
          }))
        }
      },
    },
  ],
  server: {
    host: '127.0.0.1',
    proxy: {
      '/api': { target: backend, ws: true },
      '/sub': backend,
      '/docs': backend,
      '^/m/docs/?(?:\\?|$)': backend,
      '/openapi': backend,
    },
  },
})
