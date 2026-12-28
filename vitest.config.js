import { defineConfig } from 'vitest/config'
import path from 'path'

export default defineConfig({
  resolve: {
    alias: {
      '@hotwired/stimulus': path.resolve(__dirname, './test/javascript/stimulus.js'),
      'components': path.resolve(__dirname, './app/javascript/components'),
      'helpers': path.resolve(__dirname, './app/javascript/helpers')
    }
  },
  test: {
    environment: 'jsdom',
    setupFiles: ['./test/javascript/setup.js'],
    globals: true,
    include: ['test/javascript/**/*.test.js']
  }
})
