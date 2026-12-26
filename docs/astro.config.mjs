// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

export default defineConfig({
	site: 'https://sting.kevinformatics.com',
	// These used to be pages of their own.
	redirects: {
		'/getting-started': '/#get-started',
		'/why-sting': '/#why-sting',
	},
	integrations: [
		starlight({
			title: 'Sting',
			logo: { src: './src/assets/sting.png', alt: '' },
			customCss: ['./src/styles.css'],
			favicon: '/favicon.png',
			description: 'User guide for Sting, a native macOS editor with live preview.',
			sidebar: [
				{ label: 'Start here', slug: 'index' },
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
					items: ['reference/keyboard-shortcuts', 'reference/speed', 'reference/known-limits'],
				},
			],
		}),
	],
});
