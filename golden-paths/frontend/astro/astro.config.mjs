import { defineConfig } from 'astro/config';
import node from '@astrojs/node';
import react from '@astrojs/react';

// SSR (output: 'server') so the .ts endpoints and the SSR-rendered demo page are both served by a
// real node server — the standalone adapter honours HOST/PORT (set in the Dockerfile / smoke).
export default defineConfig({
  output: 'server',
  adapter: node({ mode: 'standalone' }),
  // React for the views (rendered on the server, no hydration) and the create form's island (client:load). B269.
  integrations: [react()],
});
