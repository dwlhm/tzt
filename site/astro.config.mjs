import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import { PAGES, idOf } from './src/pages.mjs';

export default defineConfig({
	// The workflow that publishes tells where; elsewhere it is the root of a server.
	site: process.env.SITE_ORIGIN || undefined,
	base: process.env.SITE_BASE || '/',
	integrations: [
		starlight({
			title: 'tzt',
			description: 'A fast text editor for the terminal, where everything is text in a buffer.',
			sidebar: PAGES.map(({ label, files }) => ({ label, items: files.map((file) => ({ slug: idOf(file) })) })),
		}),
	],
});
