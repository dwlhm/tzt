import { readFile } from 'node:fs/promises';
import { posix, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineCollection } from 'astro:content';
import type { Loader, LoaderContext } from 'astro/loaders';
import { docsSchema } from '@astrojs/starlight/schema';
import { HOME, PAGES, idOf } from './pages.mjs';

const DOCS = new URL('../../docs/', import.meta.url);
const FILES: string[] = PAGES.flatMap((group) => group.files);

/** The address of a page, from another one. */
function address(from: string, to: string): string {
	const place = (file: string) => (file === HOME ? '/' : `/${idOf(file)}/`);
	return `${posix.relative(place(from), place(to)) || '.'}/`;
}

/** Links between files become links between pages. */
function withPageLinks(text: string, file: string): string {
	return text.replace(/\]\(([^)\s:#]+\.md)(#[^)\s]*)?\)/g, (_, path: string, anchor = '') => {
		const target = posix.join(posix.dirname(file), path);
		if (!FILES.includes(target)) throw new Error(`docs/${file}: ${path} is not a page of the site`);
		return `](${address(file, target)}${anchor})`;
	});
}

async function loadPage({ store, parseData, renderMarkdown, generateDigest, config }: LoaderContext, file: string) {
	const url = new URL(file, DOCS);
	const text = await readFile(url, 'utf8');
	const heading = /^# (.+)\n/.exec(text);
	if (!heading) throw new Error(`docs/${file}: the first line has to be "# <title>"`);
	const body = withPageLinks(text.slice(heading[0].length), file);
	const id = idOf(file);
	store.set({
		id,
		data: await parseData({ id, data: { title: heading[1] } }),
		body,
		filePath: relative(fileURLToPath(config.root), fileURLToPath(url)),
		digest: generateDigest(text),
		rendered: await renderMarkdown(body, { fileURL: url }),
	});
}

const docsFolder: Loader = {
	name: 'docs-folder',
	async load(context) {
		context.store.clear();
		for (const file of FILES) await loadPage(context, file);
		context.watcher?.add(fileURLToPath(DOCS));
		context.watcher?.on('change', async (path) => {
			const file = relative(fileURLToPath(DOCS), path);
			if (FILES.includes(file)) await loadPage(context, file);
		});
	},
};

export const collections = {
	docs: defineCollection({ loader: docsFolder, schema: docsSchema() }),
};
