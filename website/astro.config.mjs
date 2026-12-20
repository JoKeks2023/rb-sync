import { defineConfig } from 'astro/config'
import react from '@astrojs/react'
import tailwindcss from '@tailwindcss/vite'

export default defineConfig({
  site: 'https://jokeks2023.github.io',
  base: process.env.GITHUB_PAGES === 'true' ? '/rb-sync' : '/',
  output: 'static',
  integrations: [react()],
  vite: { plugins: [tailwindcss()] },
})
