// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// Once hosting is decided, set `site` here (and `base` if it is served from a subfolder).
export default defineConfig({
	integrations: [
		starlight({
			title: 'Sting',
			logo: { src: './src/assets/sting.png', alt: '' },
			favicon: '/favicon.png',
			description: 'User guide for Sting, a native macOS editor with live preview.',
			sidebar: [
				{ label: 'Getting started', slug: 'getting-started' },
				{ label: 'Why Sting', slug: 'why-sting' },
				{
					label: 'Guides',
					items: [
						'guides/editing',
						'guides/formatting',
						'guides/tables',
						'guides/writing-markdown',
						'guides/images-and-links',
						'guides/files',
					],
				},
				{
					label: 'Reference',
					items: ['reference/keyboard-shortcuts', 'reference/known-limits'],
				},
			],
		}),
	],
});
