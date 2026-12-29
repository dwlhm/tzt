// The pages of the site, in the order of the menu. Each is a file in docs/, which
// is the only place where the text is written.
export const PAGES = [
	{ label: 'Start here', files: ['guide.md', 'guide/install.md', 'guide/basics.md'] },
	{ label: 'Using tzt', files: ['guide/code-editing.md', 'guide/workspace.md', 'git.md', 'agent.md'] },
	{ label: 'Make it yours', files: ['guide/configuration.md', 'sources.md'] },
	{ label: 'Look it up', files: ['reference.md'] },
];

export const HOME = 'guide.md';

/** The id of the page made from a file: its address without the slashes around. */
export const idOf = (file) => (file === HOME ? 'index' : file.replace(/\.md$/, ''));
